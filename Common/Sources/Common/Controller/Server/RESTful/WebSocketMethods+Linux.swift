#if os(Linux)
    import Foundation
    import Logging
    @preconcurrency import NIOCore
    @preconcurrency import NIOHTTP1
    @preconcurrency import NIOPosix
    @preconcurrency import NIOWebSocket
    @preconcurrency import NIOSSL

    actor WebSocketClient {
        private let url: URL
        private var messageProcessor: MessageProcessor?
        private let headers: [String: String]
        static let logger: Logger = {
            var l = Logger(label: "io.opsnlops.CreatureController.WebSocketClient.Linux")
            l.logLevel = .info
            return l
        }()

        // One connection at a time (#314). `channel` is the only live connection; a close from
        // any other channel is history and changes nothing. `isConnecting` holds from the TCP
        // connect until the upgrade succeeds or the channel closes, and `reconnectTask` is the
        // one pending reconnect, so a flapping server can never fan out into many connections.
        private var channel: Channel?
        private var isConnected: Bool = false
        private var isConnecting: Bool = false
        private var shouldStayConnected: Bool = false
        private var reconnectAttempt: Int = 0
        private var reconnectTask: Task<Void, Never>?

        /// How long a connected socket may wait for the upgrade before it is closed and retried:
        /// a proxy that never answers must not hold the client in "connecting" forever.
        static let upgradeTimeout: Duration = .seconds(30)

        // Ordered ingestion pipeline: text frames are yielded into this stream synchronously
        // from the NIO event loop (which delivers frames in order) and drained by a single
        // consumer task, so messages are processed strictly in arrival order.
        private var incomingMessages: AsyncStream<Data>.Continuation?
        private var messageProcessingTask: Task<Void, Never>?

        static let shouldRefreshCachesNotification = Notification.Name(
            "WebSocketShouldRefreshCaches")
        static let didEncounterErrorNotification = Notification.Name("WebSocketDidEncounterError")

        init(url: URL, messageProcessor: MessageProcessor?, headers: [String: String] = [:]) {
            self.url = url
            self.messageProcessor = messageProcessor
            self.headers = headers
        }

        func connect() {
            shouldStayConnected = true
            startMessagePipeline()
            // Already connected, connecting, or about to retry: never a second connection.
            guard channel == nil, !isConnecting, reconnectTask == nil else { return }
            isConnecting = true
            Task { [weak self] in
                guard let self else { return }
                await self.startConnection()
            }
        }

        func disconnect() {
            shouldStayConnected = false
            reconnectAttempt = 0
            reconnectTask?.cancel()
            reconnectTask = nil
            stopMessagePipeline()
            Task { [weak self] in
                guard let self else { return }
                await self.closeChannel()
                await WebSocketStateManager.shared.setState(.disconnected)
            }
        }

        /// Start the single consumer task that drains the ingestion stream, preserving
        /// server message ordering end to end.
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

        nonisolated var isWebSocketConnected: Bool {
            get async { await isConnected }
        }

        private func startConnection() async {
            let useTLS = url.scheme?.lowercased() == "wss"
            let host = url.host ?? "localhost"
            let port = url.port ?? (useTLS ? 443 : 80)
            var path = url.path.isEmpty ? "/" : url.path
            if let query = url.query, !query.isEmpty {
                path += "?\(query)"
            }

            await WebSocketStateManager.shared.setState(.connecting)
            Self.logger.debug("Initiating NIO websocket connection to \(host):\(port)\(path)")

            let group = MultiThreadedEventLoopGroup.singleton

            let sslContext: NIOSSLContext?
            if useTLS {
                do {
                    let tlsConfiguration = TLSConfiguration.makeClientConfiguration()
                    sslContext = try NIOSSLContext(configuration: tlsConfiguration)
                } catch {
                    Self.logger.error("Failed to create TLS context: \(error.localizedDescription)")
                    await handleConnectionFailure()
                    return
                }
            } else {
                sslContext = nil
            }

            let initialHandlerName = "initial-request-handler"

            let requestPath = path
            let upgradeLogger = Logger(
                label: "io.opsnlops.CreatureController.WebSocketClient.Linux")
            let bootstrap = ClientBootstrap(group: group)
                .channelOption(ChannelOptions.socket(IPPROTO_TCP, TCP_NODELAY), value: 1)
                .channelInitializer {
                    [
                        headers = self.headers,
                        host,
                        ingest = self.incomingMessages,
                        initialHandlerName,
                        owner = self,
                        port,
                        requestPath,
                        sslContext,
                        upgradeLogger,
                    ] channel in
                    Self.configurePipeline(
                        channel: channel,
                        sslContext: sslContext,
                        host: host,
                        port: port,
                        requestPath: requestPath,
                        headers: headers,
                        initialHandlerName: initialHandlerName,
                        upgradeLogger: upgradeLogger,
                        owner: owner,
                        ingest: ingest
                    )
                }

            let connectFuture: EventLoopFuture<Channel> = {
                if port == 0 {
                    return bootstrap.connect(unixDomainSocketPath: host)
                } else {
                    return bootstrap.connect(host: host, port: port)
                }
            }()

            let chan: Channel
            do {
                chan = try await connectFuture.get()
            } catch {
                Self.logger.warning("Websocket connect failed: \(error.localizedDescription)")
                await handleConnectionFailure()
                return
            }
            guard shouldStayConnected else {
                // disconnect() ran while the TCP connect was in flight.
                isConnecting = false
                try? await chan.close()
                return
            }
            channel = chan
            Self.logger.debug("TCP connection established to \(host):\(port), awaiting upgrade")
            // The channel's close is the one signal that a connection is over, however it ends:
            // an error, the server's close frame, a failed upgrade (a proxy's 502), or us.
            chan.closeFuture.whenComplete { [weak self] _ in
                Task { await self?.channelClosed(chan) }
            }
            Task { [weak self] in
                try? await Task.sleep(for: Self.upgradeTimeout)
                await self?.upgradeDeadline(chan)
            }
        }

        /// A connection ended. Only the live one's end matters: an older channel closing late
        /// must not drop the reference to the current one, nor start another connection.
        private func channelClosed(_ closed: Channel) async {
            guard let channel, channel === closed else { return }
            self.channel = nil
            isConnected = false
            isConnecting = false
            Self.logger.info("WebSocket connection closed")
            await WebSocketStateManager.shared.setState(.disconnected)
            guard shouldStayConnected else { return }
            scheduleReconnect()
        }

        private func upgradeDeadline(_ chan: Channel) async {
            guard let channel, channel === chan, !isConnected else { return }
            Self.logger.warning(
                "WebSocket upgrade did not complete in \(Self.upgradeTimeout); closing to retry")
            try? await chan.close()
        }

        private func handleConnectionFailure() async {
            isConnected = false
            isConnecting = false
            await WebSocketStateManager.shared.setState(.disconnected)
            guard shouldStayConnected else { return }
            scheduleReconnect()
        }

        @preconcurrency
        private static func configurePipeline(
            channel: Channel,
            sslContext: NIOSSLContext?,
            host: String,
            port: Int,
            requestPath: String,
            headers: [String: String],
            initialHandlerName: String,
            upgradeLogger: Logger,
            owner: WebSocketClient,
            ingest: AsyncStream<Data>.Continuation?
        ) -> EventLoopFuture<Void> {
            let websocketUpgrader = NIOWebSocketClientUpgrader(
                requestKey: NIOWebSocketClientUpgrader.randomRequestKey(),
                maxFrameSize: 1 << 14,
                automaticErrorHandling: true
            ) { [weak owner] channel, _ in
                // A name of its own for the strong reference: shadowing `owner` made the later
                // closures capture it strongly, and their `[weak owner]` did nothing (Swift 6.4
                // warns). The handler gets the live client; each later hop takes its own weak copy
                // of that constant, as a closure running elsewhere must not read a captured var.
                guard let liveOwner = owner else {
                    return channel.eventLoop.makeSucceededFuture(())
                }
                let upgraded = channel
                return channel.pipeline.addHandler(
                    WebSocketFrameHandler(ingest: ingest)
                ).flatMap { [weak liveOwner] in
                    channel.eventLoop.submit { [weak liveOwner] in
                        guard let owner = liveOwner else { return }
                        let local = channel.localAddress?.description ?? "<unknown>"
                        let remote = channel.remoteAddress?.description ?? "<unknown>"
                        Self.logger.debug(
                            "WebSocket pipeline ready; local \(local) ⇄ remote \(remote)")
                        Task { await owner.handleUpgradeSucceeded(upgraded) }
                    }
                }
            }

            let upgradeConfig: NIOHTTPClientUpgradeConfiguration = (
                upgraders: [websocketUpgrader],
                completionHandler: { context in
                    context.pipeline.removeHandler(name: initialHandlerName).whenFailure {
                        error in
                        upgradeLogger.debug(
                            "Failed to remove initial request handler after upgrade: \(error)"
                        )
                    }
                }
            )

            do {
                // ClientBootstrap invokes its channel initializer on the channel's event loop.
                // Use NIO's synchronous pipeline view there so event-loop-confined handlers do
                // not have to cross a Sendable boundary.
                let pipeline = channel.pipeline.syncOperations
                if let sslContext {
                    let tlsHandler = try NIOSSLClientHandler(
                        context: sslContext,
                        serverHostname: host
                    )
                    try pipeline.addHandler(tlsHandler)
                }

                try pipeline.addHTTPClientHandlers(withClientUpgrade: upgradeConfig)

                let requestHandler = HTTPInitialRequestHandler(
                    host: host, port: port, path: requestPath, headers: headers,
                    logger: WebSocketClient.logger)
                try pipeline.addHandler(requestHandler, name: initialHandlerName)

                return channel.eventLoop.makeSucceededFuture(())
            } catch {
                return channel.eventLoop.makeFailedFuture(error)
            }
        }

        fileprivate func handleUpgradeSucceeded(_ upgraded: Channel) async {
            guard let channel, channel === upgraded else { return }
            isConnected = true
            isConnecting = false
            // Only a real connection resets the backoff: a proxy answering 502 to every upgrade
            // is retried ever more slowly, up to 30 s, not every 2 s forever.
            reconnectAttempt = 0
            await WebSocketStateManager.shared.setState(.connected)
            Self.logger.debug("WebSocket upgrade completed")
        }

        func sendMessage(_ message: String) async -> Result<String, ServerError> {
            guard let channel else {
                return .failure(.websocketError("websocket channel is nil"))
            }
            guard isConnected else {
                return .failure(.websocketError("websocket not connected"))
            }
            var buffer = channel.allocator.buffer(capacity: message.utf8.count)
            buffer.writeString(message)
            let frame = WebSocketFrame(fin: true, opcode: .text, data: buffer)
            do {
                Self.logger.trace("Sending websocket text frame length=\(message.utf8.count)")
                try await channel.writeAndFlush(frame)
                return .success("Message sent successfully")
            } catch {
                Self.logger.warning("Failed to send message: \(error.localizedDescription)")
                // Its close future reconnects.
                try? await channel.close()
                return .failure(
                    .websocketError("Failed to send message: \(error.localizedDescription)"))
            }
        }

        private func decodeIncomingMessage(_ data: Data) async {
            Self.logger.debug("Attempting to decode an incoming message from the websocket")
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            do {
                let commandDTO = try decoder.decode(BasicCommandDTO.self, from: data)
                Self.logger.debug("Incoming command: \(commandDTO.command)")
                let messageType = ServerMessageType(from: commandDTO.command)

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
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<CacheInvalidation>.self, from: data)
                    await messageProcessor?.processCacheInvalidation(messageDTO.payload)
                case .playlistStatus:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<PlaylistStatus>.self, from: data)
                    await messageProcessor?.processPlaylistStatus(messageDTO.payload)
                case .emergencyStop:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<EmergencyStop>.self, from: data)
                    await messageProcessor?.processEmergencyStop(messageDTO.payload)
                case .watchdogWarning:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<WatchdogWarning>.self, from: data)
                    await messageProcessor?.processWatchdogWarning(messageDTO.payload)
                case .jobProgress:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<JobProgress>.self, from: data)
                    await messageProcessor?.processJobProgress(messageDTO.payload)
                case .jobComplete:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<JobCompletion>.self, from: data)
                    await messageProcessor?.processJobComplete(messageDTO.payload)
                case .idleStateChanged:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<IdleStateChanged>.self, from: data)
                    await messageProcessor?.processIdleStateChanged(messageDTO.payload)
                case .creatureActivity:
                    let messageDTO = try decoder.decode(
                        WebSocketMessageDTO<CreatureActivity>.self, from: data)
                    await messageProcessor?.processCreatureActivity(messageDTO.payload)
                default:
                    Self.logger.warning(
                        "Unknown message type: \(commandDTO.command), data: \(data)")
                }

            } catch {
                Self.logger.error(
                    "Error decoding message: \(error.localizedDescription), details: \(error)")
                let payloadString: String
                if let utf8 = String(data: data, encoding: .utf8) {
                    payloadString = utf8
                } else {
                    payloadString = data.base64EncodedString()
                }
                let preview = payloadString.prefix(2048)
                Self.logger.error("Offending payload (utf8 if possible, else base64): \(preview)")
            }
        }

        private func closeChannel() async {
            let closing = channel
            channel = nil
            isConnected = false
            isConnecting = false
            try? await closing?.close()
        }

        /// Retry after a backoff of 2, 4, 8, 16, then 30 s. There is at most one pending retry,
        /// however many ways a connection was seen to end.
        private func scheduleReconnect() {
            guard reconnectTask == nil else { return }
            reconnectAttempt += 1
            let delay = min(pow(2.0, Double(reconnectAttempt)), 30)
            Self.logger.info("Reconnecting the websocket in \(Int(delay))s")
            reconnectTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                await self?.reconnectNow()
            }
        }

        private func reconnectNow() {
            // A cancelled retry belongs to a disconnect(); a newer one may already be pending.
            guard !Task.isCancelled else { return }
            reconnectTask = nil
            guard shouldStayConnected else { return }
            connect()
        }
    }

    private final class HTTPInitialRequestHandler: ChannelInboundHandler, RemovableChannelHandler,
        @unchecked Sendable
    {
        // Use a wide inbound type so post-upgrade websocket frames don't crash this handler.
        typealias InboundIn = Any
        typealias OutboundOut = HTTPClientRequestPart

        private let host: String
        private let port: Int
        private let path: String
        private let headers: [String: String]
        private let logger: Logger
        private var responseBuffer: ByteBuffer?
        private var sawUpgradeFailure: Bool = false
        private var upgradeSucceeded: Bool = false

        init(host: String, port: Int, path: String, headers: [String: String], logger: Logger) {
            self.host = host
            self.port = port
            self.path = path
            self.headers = headers
            self.logger = logger
        }

        func channelActive(context: ChannelHandlerContext) {
            var head = HTTPRequestHead(version: .http1_1, method: .GET, uri: path)
            let hostHeader = port == 80 || port == 443 ? host : "\(host):\(port)"
            head.headers.add(name: "Host", value: hostHeader)
            head.headers.add(name: "Sec-WebSocket-Protocol", value: "websocket")
            // The client's own User-Agent arrives in `headers` when the program set one.
            if headers["User-Agent"] == nil {
                head.headers.add(name: "User-Agent", value: "creature-server-client (Linux NIO)")
            }
            for (key, value) in headers {
                head.headers.add(name: key, value: value)
            }
            logger.debug(
                "Sending websocket upgrade request to \(hostHeader)\(path) with headers: \(head.headers)"
            )
            print("[ws-debug] upgrade request headers -> \(head.headers)")

            context.write(self.wrapOutboundOut(.head(head)), promise: nil)
            context.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil)
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            if upgradeSucceeded {
                // After a successful upgrade the handler is pending removal; pass through without decoding.
                context.fireChannelRead(data)
                return
            }
            let inbound = self.unwrapInboundIn(data)
            guard let part = inbound as? HTTPClientResponsePart else {
                // We received something other than an HTTP response part; forward it.
                logger.debug("Non-HTTP inbound before upgrade completion: \(inbound)")
                print("[ws-debug] non-HTTP inbound before upgrade completion: \(inbound)")
                context.fireChannelRead(data)
                return
            }
            switch part {
            case .head(let response):
                logger.debug(
                    "Received upgrade response status \(response.status.code) headers: \(response.headers)"
                )
                print(
                    "[ws-debug] response head status \(response.status.code) headers \(response.headers)"
                )
                if response.status == HTTPResponseStatus.switchingProtocols {
                    upgradeSucceeded = true
                    logger.debug("Upgrade confirmed; removing initial HTTP handler")
                    print("[ws-debug] upgrade confirmed; removing HTTP handler")
                    _ = context.pipeline.removeHandler(self)
                    return
                } else {
                    logger.warning(
                        "WebSocket upgrade failed with HTTP status \(response.status.code). Closing channel."
                    )
                    sawUpgradeFailure = true
                }
            case .body(var bytes):
                if sawUpgradeFailure {
                    if responseBuffer == nil {
                        responseBuffer =
                            context.channel.allocator.buffer(capacity: bytes.readableBytes)
                    }
                    responseBuffer?.writeBuffer(&bytes)
                }
            case .end:
                if sawUpgradeFailure {
                    if let body = responseBuffer, body.readableBytes > 0 {
                        let preview =
                            body.getString(
                                at: body.readerIndex, length: min(body.readableBytes, 2048))
                            ?? "<non-utf8 response body>"
                        logger.warning("Upgrade failure body preview: \(preview)")
                    }
                    responseBuffer = nil
                    sawUpgradeFailure = false
                    context.close(promise: nil)
                    return
                }
            }

            context.fireChannelRead(data)
        }
    }

    private final class WebSocketFrameHandler: ChannelDuplexHandler, @unchecked Sendable {
        typealias InboundIn = WebSocketFrame
        typealias OutboundIn = Never
        typealias OutboundOut = WebSocketFrame

        private let ingest: AsyncStream<Data>.Continuation?

        init(ingest: AsyncStream<Data>.Continuation?) {
            self.ingest = ingest
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let frame = self.unwrapInboundIn(data)
            WebSocketClient.logger.debug(
                "Received websocket frame opcode=\(frame.opcode) length=\(frame.unmaskedData.readableBytes)"
            )

            switch frame.opcode {
            case .text:
                // Yield synchronously on the event loop so message order is preserved;
                // hopping through a Task here would let frames race each other.
                var unmasked = frame.unmaskedData
                if let bytes = unmasked.readBytes(length: unmasked.readableBytes) {
                    ingest?.yield(Data(bytes))
                }
            // Control frames are answered here, on this channel's own event loop: an actor hop
            // could answer on, or close, a newer connection.
            case .ping:
                let pong = WebSocketFrame(fin: true, opcode: .pong, data: frame.data)
                context.writeAndFlush(self.wrapOutboundOut(pong), promise: nil)
            case .connectionClose:
                context.close(promise: nil)
            default:
                break
            }
        }

        // An error only closes the channel. The client hears every end of a connection once,
        // from its close future (#314); this and channelInactive both used to reconnect, so each
        // failure scheduled two connections.
        func errorCaught(context: ChannelHandlerContext, error: Error) {
            WebSocketClient.logger.warning("Websocket channel error: \(error.localizedDescription)")
            context.close(promise: nil)
        }
    }
#endif
