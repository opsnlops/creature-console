import Foundation
import Logging

#if canImport(Network)
    import Network
#endif

#if canImport(UIKit)
    import UIKit
#endif
#if canImport(AppKit)
    import AppKit
#endif

// WebSocket connection states
public enum WebSocketConnectionState: CustomStringConvertible, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
    case closing

    public var description: String {
        switch self {
        case .disconnected:
            return "Disconnected"
        case .connecting:
            return "Connecting"
        case .connected:
            return "Connected"
        case .reconnecting:
            return "Reconnecting"
        case .closing:
            return "Closing"
        }
    }
}

struct BasicCommandDTO: Codable {
    let command: String
}


extension CreatureServerClient {


    /**
     Connect to the websocket, using the following processor
     */
    public func connectWebsocket(processor: MessageProcessor) async {
        self.processor = processor

        // Tear down any existing client first so this is safe to call as a "reconnect".
        // Without this, the old client leaks *live*: its socket and pipeline task keep the
        // actor alive, its own auto-reconnect keeps it online, and both clients feed the
        // processor — every server message gets handled twice (issue #45).
        if let existing = webSocketClient {
            await existing.disconnect()
            webSocketClient = nil
        }

        // Notify state change to connecting
        await WebSocketStateManager.shared.setState(.connecting)

        guard let url = URL(string: makeBaseURL(.websocket) + "/websocket") else {
            logger.error("Invalid URL for WebSocket connection.")
            NotificationCenter.default.post(
                name: WebSocketClient.didEncounterErrorNotification,
                object: "Invalid URL for WebSocket connection."
            )
            await WebSocketStateManager.shared.setState(.disconnected)
            return
        }

        // Build headers if API key is configured
        var headers: [String: String] = [:]
        if let key = apiKey {
            headers["x-acw-api-key"] = key
        }

        // Set Host header when using proxy
        if serverProxyHost != nil, apiKey != nil {
            headers["Host"] = "\(serverHostname):\(serverPort)"
        }

        if let userAgent {
            headers["User-Agent"] = userAgent
        }

        // Create the websocket client
        webSocketClient = WebSocketClient(url: url, messageProcessor: processor, headers: headers)
        await webSocketClient?.connect()
    }


    public func disconnectWebsocket() async -> Result<String, ServerError> {

        guard let ws = webSocketClient else {
            return .failure(
                .websocketError("Unable to disconnect because the websocket client doesn't exist"))
        }

        guard await ws.isWebSocketConnected else {
            return .failure(
                .websocketError(
                    "Unable to disconnect the websocket because we're not already connected"))
        }

        await ws.disconnect()
        webSocketClient = nil
        logger.debug("disconnected from the websocket")
        return .success("Disconnected from the websocket")

    }


    public func sendMessage(_ message: String) async -> Result<String, ServerError> {

        guard !message.isEmpty else {
            return .failure(.communicationError("unable to send an empty string to the server"))
        }

        guard let ws = webSocketClient else {
            return .failure(
                .websocketError("Unable to send message because the websocket client doesn't exist")
            )
        }

        let result = await ws.sendMessage(message)
        switch result {
        case (.success(let successMessage)):
            // Stream frames come through here at 50Hz, so a successful send is
            // trace-level news (swift-log has a real trace level below debug).
            logger.trace("message sent successfully: \(message)")
            return .success(successMessage)
        case (.failure(let error)):
            logger.warning("unable to send message: \(error.localizedDescription)")
            return .failure(error)
        }
    }

}


#if !os(Linux)
    actor WebSocketClient {
        private var task: URLSessionWebSocketTask?
        private let session: URLSession
        private var isConnected: Bool = false
        private var pingTask: Task<Void, Never>?
        private var lastPongReceivedAt: Date?
        private let pingInterval: TimeInterval = 15  // Send ping every 15 seconds
        private let pingTimeoutInterval: TimeInterval = 30  // Consider dead if no pong in 30 seconds

        private var reconnectTask: Task<Void, Never>?
        private var reconnectAttempt: Int = 0
        private var shouldStayConnected: Bool = false
        private var isConnecting: Bool = false  // Prevent concurrent connection attempts
        #if canImport(Network)
            private var isNetworkPathSatisfied: Bool = false
            private var pathMonitor: NWPathMonitor?
            private let pathMonitorQueue = DispatchQueue(label: "WebSocketPathMonitor")
        #else
            private var isNetworkPathSatisfied: Bool = true
        #endif

        #if canImport(UIKit)
            private var foregroundObserver: NSObjectProtocol?
            private var backgroundObserver: NSObjectProtocol?
        #endif
        #if canImport(AppKit)
            private var willSleepObserver: NSObjectProtocol?
            private var didWakeObserver: NSObjectProtocol?
            private var appDidBecomeActiveObserver: NSObjectProtocol?
        #endif

        private let url: URL
        private var messageProcessor: MessageProcessor?
        private let headers: [String: String]

        // Ordered ingestion pipeline: incoming frames are queued here and consumed by a
        // single task, so messages are processed strictly in arrival order instead of
        // racing each other through fire-and-forget Tasks.
        private var incomingMessages: AsyncStream<Data>.Continuation?
        private var messageProcessingTask: Task<Void, Never>?

        private let logger = Logger(label: "io.opsnlops.CreatureController.WebSocketClient")

        static let shouldRefreshCachesNotification = Notification.Name(
            "WebSocketShouldRefreshCaches")
        static let didEncounterErrorNotification = Notification.Name("WebSocketDidEncounterError")

        private var hasAlertedForDisconnect: Bool = false

        private var consecutiveErrorCount: Int = 0
        private let errorNotificationSuppressionThreshold: Int = 2
        private var suppressErrorNotifications: Bool = false

        init(url: URL, messageProcessor: MessageProcessor?, headers: [String: String] = [:]) {
            self.url = url
            self.messageProcessor = messageProcessor
            self.headers = headers

            logger.debug("attempting to make a new WebSocketClient with url \(url)")

            // Create URLSession configuration
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 5.0
            self.session = URLSession(configuration: config)
        }

        private func isNetworkAvailable() -> Bool {
            return isNetworkPathSatisfied
        }

        /// Start the single consumer task that drains the ingestion stream. Because there's
        /// exactly one loop awaiting each message before taking the next, server ordering is
        /// preserved end to end (an emergency stop can never be overtaken by a sensor report
        /// that arrived before it).
        private func startMessagePipeline() {
            guard messageProcessingTask == nil else { return }

            let (stream, continuation) = AsyncStream.makeStream(of: Data.self)
            incomingMessages = continuation
            messageProcessingTask = Task { [weak self] in
                for await data in stream {
                    await self?.decodeIncomingMessage(data)
                }
            }
        }

        private func stopMessagePipeline() {
            incomingMessages?.finish()
            incomingMessages = nil
            messageProcessingTask = nil
        }

        #if canImport(Network)
            private func handlePathUpdate(_ path: NWPath) async {
                if path.status == .satisfied {
                    logger.debug(
                        "Network path now satisfied. Available interfaces: \(path.availableInterfaces.map { $0.type })"
                    )
                    isNetworkPathSatisfied = true
                    suppressErrorNotifications = false
                    consecutiveErrorCount = 0

                    // Only attempt reconnect if we should stay connected and we're actually disconnected
                    if shouldStayConnected, !isConnected {
                        logger.debug("Network recovered, initiating immediate reconnect")
                        await scheduleReconnect(immediate: true)
                    }
                } else {
                    // Network is unavailable (could be airplane mode, no WiFi, etc.)
                    let reason: String
                    if path.availableInterfaces.isEmpty {
                        reason =
                            "No network interfaces available (likely airplane mode or all radios off)"
                    } else {
                        reason = "Network path unsatisfied (status: \(path.status))"
                    }

                    logger.warning("Network became unreachable: \(reason)")
                    isNetworkPathSatisfied = false
                    suppressErrorNotifications = true

                    // Cancel ALL reconnect attempts immediately
                    reconnectTask?.cancel()
                    reconnectTask = nil

                    // Properly clean up the connection when network becomes unavailable
                    if isConnected || isConnecting || task != nil {
                        logger.debug("Cleaning up WebSocket connection due to network loss")
                        isConnected = false
                        isConnecting = false

                        // Cancel ongoing tasks to avoid wasted resources
                        pingTask?.cancel()
                        pingTask = nil

                        // Close the WebSocket task gracefully
                        task?.cancel(
                            with: .goingAway, reason: "Network unavailable".data(using: .utf8))
                        task = nil
                    }

                    // Set appropriate state - but DON'T trigger any reconnects
                    if shouldStayConnected {
                        await WebSocketStateManager.shared.setState(.reconnecting)
                    } else {
                        await WebSocketStateManager.shared.setState(.disconnected)
                    }
                }
            }
        #endif

        #if canImport(UIKit)
            @MainActor
            private func handleWillEnterForeground() async {
                await self.handleAppWillEnterForeground()
            }
        #endif

        private func handleAppWillEnterForeground() async {
            logger.debug("App will enter foreground. Considering reconnect.")
            suppressErrorNotifications = false
            consecutiveErrorCount = 0

            // Check if network is available before attempting reconnect
            if shouldStayConnected, !isConnected {
                if isNetworkAvailable() {
                    logger.debug("Network is available, initiating reconnect after foreground")
                    await scheduleReconnect(immediate: true)
                } else {
                    logger.debug(
                        "Network unavailable after foreground, waiting for path monitor to signal network restoration"
                    )
                }
            }
        }

        private func handleDidEnterBackground() async {
            logger.debug("App did enter background. Pausing pings.")
            suppressErrorNotifications = true
            await pausePinging()
        }

        private func handleWillSleep() async {
            logger.debug("System will sleep. Marking connection down and pausing.")
            suppressErrorNotifications = true
            isConnected = false
            await pausePinging()
        }

        private func handleWakeOrActivate() async {
            logger.debug("Wake/Activate. Considering reconnect and resuming pings.")
            suppressErrorNotifications = false
            consecutiveErrorCount = 0

            // Check if network is available before attempting reconnect
            if shouldStayConnected, !isConnected {
                if isNetworkAvailable() {
                    logger.debug("Network is available, initiating reconnect after wake/activate")
                    await scheduleReconnect(immediate: true)
                } else {
                    logger.debug(
                        "Network unavailable after wake/activate, waiting for path monitor to signal network restoration"
                    )
                }
            }

            await resumePingingIfNeeded()
            NotificationCenter.default.post(
                name: WebSocketClient.shouldRefreshCachesNotification, object: nil)
        }

        private func performScheduledReconnect(immediate: Bool) async {
            if immediate {
                await attemptReconnect()
                return
            }
            let delay = nextBackoffDelay()
            logger.debug(
                "Scheduling reconnect in \(String(format: "%.2f", delay))s (attempt #\(reconnectAttempt + 1))"
            )
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            await attemptReconnect()
        }

        private func setupLifecycleMonitoring() {
            #if canImport(Network)
                // Monitor network path changes
                let monitor = NWPathMonitor()
                self.pathMonitor = monitor
                // Set initial network state
                self.isNetworkPathSatisfied = monitor.currentPath.status == .satisfied
                monitor.pathUpdateHandler = { [weak self] path in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handlePathUpdate(path)
                    }
                }
                monitor.start(queue: pathMonitorQueue)
            #else
                self.isNetworkPathSatisfied = true
            #endif

            #if canImport(UIKit)
                // Observe app lifecycle to reconnect when returning to foreground
                foregroundObserver = NotificationCenter.default.addObserver(
                    forName: UIApplication.willEnterForegroundNotification, object: nil,
                    queue: OperationQueue.main
                ) { [weak self] (_: Notification) in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handleWakeOrActivate()
                    }
                }

                backgroundObserver = NotificationCenter.default.addObserver(
                    forName: UIApplication.didEnterBackgroundNotification, object: nil,
                    queue: OperationQueue.main
                ) { [weak self] (_: Notification) in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handleDidEnterBackground()
                    }
                }
            #endif
            #if canImport(AppKit)
                // Observe macOS sleep/wake and activation to maintain/reconnect the socket
                let nc = NSWorkspace.shared.notificationCenter

                willSleepObserver = nc.addObserver(
                    forName: NSWorkspace.willSleepNotification, object: nil,
                    queue: OperationQueue.main
                ) { [weak self] (_: Notification) in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handleWillSleep()
                    }
                }

                didWakeObserver = nc.addObserver(
                    forName: NSWorkspace.didWakeNotification, object: nil,
                    queue: OperationQueue.main
                ) { [weak self] (_: Notification) in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handleWakeOrActivate()
                    }
                }

                appDidBecomeActiveObserver = nc.addObserver(
                    forName: NSApplication.didBecomeActiveNotification, object: nil,
                    queue: OperationQueue.main
                ) { [weak self] (_: Notification) in
                    Task { [weak self] in
                        guard let self else { return }
                        await self.handleWakeOrActivate()
                    }
                }
            #endif
        }

        private func teardownLifecycleMonitoring() {
            #if canImport(Network)
                pathMonitor?.cancel()
                pathMonitor = nil
            #endif
            #if canImport(UIKit)
                if let fg = foregroundObserver { NotificationCenter.default.removeObserver(fg) }
                if let bg = backgroundObserver { NotificationCenter.default.removeObserver(bg) }
                foregroundObserver = nil
                backgroundObserver = nil
            #endif
            #if canImport(AppKit)
                let nc = NSWorkspace.shared.notificationCenter
                if let o = willSleepObserver { nc.removeObserver(o) }
                if let o = didWakeObserver { nc.removeObserver(o) }
                if let o = appDidBecomeActiveObserver { nc.removeObserver(o) }
                willSleepObserver = nil
                didWakeObserver = nil
                appDidBecomeActiveObserver = nil
            #endif
        }

        private func scheduleReconnect(immediate: Bool = false) async {
            reconnectTask?.cancel()
            reconnectTask = Task { [weak self] in
                guard let self else { return }
                await self.performScheduledReconnect(immediate: immediate)
            }
        }

        private func nextBackoffDelay() -> Double {
            // Exponential backoff with jitter: base 1s, cap 30s
            let base: Double = 1
            let maxDelay: Double = 30
            let exp = min(reconnectAttempt, 5)  // cap exponent growth
            let raw = pow(2.0, Double(exp)) * base
            let jitter = Double.random(in: 0...0.5)
            return min(raw + jitter, maxDelay)
        }

        private func attemptReconnect() async {
            // Prevent concurrent reconnection attempts
            guard shouldStayConnected, !isConnected, !isConnecting else {
                if isConnecting {
                    logger.debug("Already connecting, skipping reconnect attempt")
                }
                return
            }

            // CRITICAL: Do not attempt reconnect if network is unavailable
            guard isNetworkAvailable() else {
                logger.debug(
                    "Skipping reconnect attempt #\(reconnectAttempt + 1) - network unavailable. Waiting for network restoration."
                )
                return
            }

            reconnectAttempt += 1
            self.logger.debug("Attempting websocket reconnect (attempt #\(reconnectAttempt))")
            await WebSocketStateManager.shared.setState(.reconnecting)
            self.connect()
            // If connect succeeds, startReceiving() will loop. We'll mark success here after a small check.
            // Give it a moment to establish; if still not connected, schedule another try.
            try? await Task.sleep(for: .seconds(1))
            if !isConnected, !isConnecting {
                // Only schedule another reconnect if network is still available
                if isNetworkAvailable() {
                    await scheduleReconnect()
                } else {
                    logger.debug("Network became unavailable, stopping reconnect attempts")
                }
            } else if isConnected {
                reconnectAttempt = 0
            }
        }

        func connect() {
            // Prevent concurrent connection attempts
            guard !isConnecting else {
                logger.debug("Connection already in progress, ignoring duplicate connect() call")
                return
            }

            shouldStayConnected = true
            isConnecting = true
            reconnectTask?.cancel()
            setupLifecycleMonitoring()
            startMessagePipeline()

            var request = URLRequest(url: url)
            request.timeoutInterval = 5

            // Apply headers if any are configured
            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }

            // Never leave a previous task alive behind a new one: an undead twin keeps the
            // TCP connection open and the server broadcasting to a socket nobody reads
            // (issue #45).
            task?.cancel(with: .goingAway, reason: nil)
            task = session.webSocketTask(with: request)
            task?.resume()
            // DO NOT set isConnected = true here - wait for first message to confirm connection
            hasAlertedForDisconnect = false
            // Don't reset reconnectAttempt here - it's managed by attemptReconnect
            consecutiveErrorCount = 0
            suppressErrorNotifications = false
            lastPongReceivedAt = Date()  // Reset pong timer on connect

            logger.debug("websocket connection initiated, waiting for first message")
            Task {
                await WebSocketStateManager.shared.setState(.connecting)
            }
            startReceiving()
            startPinging()
        }

        func disconnect() {
            shouldStayConnected = false
            reconnectTask?.cancel()

            Task {
                await WebSocketStateManager.shared.setState(.closing)
            }

            task?.cancel(with: .goingAway, reason: nil)
            pingTask?.cancel()
            reconnectTask?.cancel()
            task = nil
            pingTask = nil
            isConnected = false
            isConnecting = false

            teardownLifecycleMonitoring()
            stopMessagePipeline()

            logger.debug("websocket is disconnected")
            Task {
                await WebSocketStateManager.shared.setState(.disconnected)
            }
        }

        nonisolated var isWebSocketConnected: Bool {
            get async {
                await isConnected
            }
        }

        private func startReceiving() {
            guard let task = task else { return }

            Task { [weak self] in
                do {
                    let message = try await task.receive()
                    await self?.handleMessage(message)
                    if await self?.isConnected == true {
                        await self?.startReceiving()
                    }
                } catch {
                    await self?.handleError(error)
                    // Only schedule reconnect if network is available
                    if await self?.shouldStayConnected == true,
                        await self?.isNetworkAvailable() == true
                    {
                        await self?.scheduleReconnect()
                    }
                }
            }
        }

        private func startPinging() {
            pingTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self = self else { break }

                    // Send ping if connected
                    if await self.isConnected {
                        await self.task?.sendPing { [weak self] error in
                            Task {
                                guard let self = self else { return }
                                if let error = error {
                                    self.logger.warning(
                                        "Ping failed: \(error.localizedDescription)")
                                    await self.handlePingFailure(error)
                                } else {
                                    self.logger.debug("Ping sent successfully")
                                    await self.recordPongReceived()
                                }
                            }
                        }
                    } else {
                        break
                    }

                    // Sleep in smaller intervals to check timeout more frequently
                    for _ in 0..<3 {
                        try? await Task.sleep(for: .seconds(5))
                        guard !Task.isCancelled else { break }

                        // Check for ping timeout every 5 seconds
                        let lastPong = await self.lastPongReceivedAt
                        if let lastPong = lastPong {
                            let timeSinceLastPong = Date().timeIntervalSince(lastPong)
                            if timeSinceLastPong > self.pingTimeoutInterval {
                                self.logger.warning(
                                    "Ping timeout: no pong received in \(String(format: "%.1f", timeSinceLastPong))s"
                                )
                                await self.handlePingTimeout()
                                return
                            }
                        }
                    }
                }
            }
        }

        private func recordPongReceived() {
            lastPongReceivedAt = Date()
        }

        private func handlePingTimeout() async {
            logger.warning("Ping timeout detected, treating as disconnection")
            isConnected = false
            pingTask?.cancel()
            pingTask = nil
            await WebSocketStateManager.shared.setState(.disconnected)

            // Only schedule reconnect if network is available
            if shouldStayConnected, isNetworkAvailable() {
                await scheduleReconnect()
            }
        }

        private func handlePingFailure(_ error: Error) async {
            logger.warning("Ping failure detected, treating as disconnection")
            isConnected = false
            pingTask?.cancel()
            pingTask = nil
            await WebSocketStateManager.shared.setState(.disconnected)

            // Only schedule reconnect if network is available
            if shouldStayConnected, isNetworkAvailable() {
                await scheduleReconnect()
            }
        }

        private func pausePinging() async {
            pingTask?.cancel()
            pingTask = nil
            logger.debug("Ping paused")
        }

        private func resumePingingIfNeeded() async {
            guard isConnected, pingTask == nil else { return }
            logger.debug("Resuming ping task")
            startPinging()
        }

        private func handleMessage(_ message: URLSessionWebSocketTask.Message) {
            // Mark as connected when we receive our first message
            if !isConnected {
                isConnected = true
                isConnecting = false  // Connection successful
                reconnectAttempt = 0  // Reset on successful connection
                logger.debug("WebSocket connection established (first message received)")
                Task {
                    await WebSocketStateManager.shared.setState(.connected)
                    // Notify caches to refresh now that we're truly connected
                    NotificationCenter.default.post(
                        name: WebSocketClient.shouldRefreshCachesNotification, object: nil)
                }
            }

            consecutiveErrorCount = 0
            switch message {
            case .string(let text):
                logger.trace("string received from the websocket: \(text)")
                if let data = text.data(using: .utf8) {
                    incomingMessages?.yield(data)
                } else {
                    logger.warning("unable to decode incoming string as UTF-8: \(text)")
                }
            case .data(let data):
                logger.debug("Received binary data: \(data.count) bytes")
            @unknown default:
                logger.warning("Received unknown message type")
            }
        }

        private func handleError(_ error: Error) async {
            isConnected = false
            isConnecting = false  // Connection failed
            pingTask?.cancel()
            reconnectTask?.cancel()
            await pausePinging()

            await WebSocketStateManager.shared.setState(.disconnected)

            if let urlError = error as? URLError {
                logger.warning("websocket encountered URLError: \(urlError.localizedDescription)")
            } else {
                logger.warning("websocket encountered an error: \(error.localizedDescription)")
            }

            if suppressErrorNotifications {
                logger.debug(
                    "Suppressing websocket error while in background/sleep or offline: \(error.localizedDescription)"
                )
            } else {
                consecutiveErrorCount += 1
                if consecutiveErrorCount <= errorNotificationSuppressionThreshold {
                    logger.debug(
                        "Suppressing transient websocket error (\(consecutiveErrorCount)/\(errorNotificationSuppressionThreshold)): \(error.localizedDescription)"
                    )
                } else if !hasAlertedForDisconnect {
                    NotificationCenter.default.post(
                        name: WebSocketClient.didEncounterErrorNotification,
                        object:
                            "Lost connection to server. Will attempt to reconnect. Error: \(error.localizedDescription)"
                    )
                    hasAlertedForDisconnect = true
                }
            }
        }

        func sendMessage(_ message: String) async -> Result<String, ServerError> {
            guard let task = task else {
                return .failure(.websocketError("websocket task is nil"))
            }

            guard isConnected else {
                return .failure(
                    .websocketError("Unable to send message because we're not connected"))
            }

            do {
                logger.trace("sending message on websocket: \(message)")
                try await task.send(.string(message))
                return .success("Message sent successfully")
            } catch {
                logger.warning("Failed to send message: \(error.localizedDescription)")
                // Mark as disconnected and attempt a reconnect if desired
                self.isConnected = false
                await self.scheduleReconnect()
                return .failure(
                    .websocketError("Failed to send message: \(error.localizedDescription)"))
            }
        }

        private func decodeIncomingMessage(_ data: Data) async {
            // Sensor streams flow through here several times a second, so
            // per-message decode narration is trace-level only.
            logger.trace("Attempting to decode an incoming message from the websocket")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            do {
                // Decode just to get the command first
                let commandDTO = try decoder.decode(BasicCommandDTO.self, from: data)
                logger.trace("Incoming command: \(commandDTO.command)")
                let messageType = ServerMessageType(from: commandDTO.command)

                // Now decode the full message based on the command
                switch messageType {
                case .notice:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<Notice>.self, from: data)
                    await messageProcessor?.processNotice(messageDTO.payload)
                case .logging:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<ServerLogItem>.self, from: data)
                    await messageProcessor?.processLog(messageDTO.payload)
                case .serverCounters:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<ServerCountersPayload>.self, from: data)
                    await messageProcessor?.processSystemCounters(messageDTO.payload)
                case .statusLights:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<VirtualStatusLightsDTO>.self, from: data)
                    await messageProcessor?.processStatusLights(messageDTO.payload)
                case .motorSensorReport:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<MotorSensorReport>.self, from: data)
                    await messageProcessor?.processMotorSensorReport(messageDTO.payload)
                case .dynamixelSensorReport:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<DynamixelSensorReport>.self, from: data)
                    await messageProcessor?.processDynamixelSensorReport(messageDTO.payload)
                case .boardSensorReport:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<BoardSensorReport>.self, from: data)
                    await messageProcessor?.processBoardSensorReport(messageDTO.payload)
                case .hostSensorReport:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<HostSensorReport>.self, from: data)
                    await messageProcessor?.processHostSensorReport(messageDTO.payload)
                case .cacheInvalidation:
                    logger.debug("cache-invalidation")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<CacheInvalidation>.self, from: data)
                    await messageProcessor?.processCacheInvalidation(messageDTO.payload)
                case .playlistStatus:
                    logger.debug("playlist")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<PlaylistStatus>.self, from: data)
                    await messageProcessor?.processPlaylistStatus(messageDTO.payload)
                case .emergencyStop:
                    logger.debug("emergency-stop")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<EmergencyStop>.self, from: data)
                    await messageProcessor?.processEmergencyStop(messageDTO.payload)
                case .watchdogWarning:
                    logger.debug("watchdog-warning")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<WatchdogWarning>.self, from: data)
                    await messageProcessor?.processWatchdogWarning(messageDTO.payload)
                case .jobProgress:
                    logger.debug("job-progress")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<JobProgress>.self, from: data)
                    await messageProcessor?.processJobProgress(messageDTO.payload)
                case .jobComplete:
                    logger.debug("job-complete")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<JobCompletion>.self, from: data)
                    await messageProcessor?.processJobComplete(messageDTO.payload)
                case .idleStateChanged:
                    logger.debug("idle-state-changed")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<IdleStateChanged>.self, from: data)
                    await messageProcessor?.processIdleStateChanged(messageDTO.payload)
                case .creatureActivity:
                    logger.debug("creature-activity")
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<CreatureActivity>.self, from: data)
                    await messageProcessor?.processCreatureActivity(messageDTO.payload)
                default:
                    logger.warning("Unknown message type: \(commandDTO.command), data: \(data)")
                }

            } catch {
                logger.error(
                    "Error decoding message: \(error.localizedDescription), details: \(error)")
                let payloadString: String
                if let utf8 = String(data: data, encoding: .utf8) {
                    payloadString = utf8
                } else {
                    payloadString = data.base64EncodedString()
                }
                let preview = payloadString.prefix(2048)
                logger.error("Offending payload (utf8 if possible, else base64): \(preview)")
            }
        }
    }
#endif
