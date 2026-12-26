#if os(macOS) || os(iOS) || os(tvOS)
    import Common
    import Foundation
    import Network
    import OSLog

    /// What live playback needs from an output, so its timing can be tested without hardware.
    protocol SpatialLiveAudioRendering: SpatialSimulationAudioRendering {
        var renderQuantumFrames: Int { get }
        var outputUnderruns: UInt64 { get }
        var isOutputRunning: Bool { get }
        func observeOutputChanges(_ handler: @escaping @Sendable () -> Void)
        func recoverOutput() throws
    }

    extension SpatialAudioRenderer: SpatialLiveAudioRendering {}

    enum SpatialLiveBufferPolicy {
        static func targetQueuedFrames(
            requestedDelayFrames: Int,
            renderQuantumFrames: Int
        ) -> Int {
            max(
                requestedDelayFrames,
                renderQuantumFrames + Int(RTPAudioConstants.framesPerPacket)
            )
        }
    }

    enum SpatialRTCPPreroll {
        static func frameCount(
            until enqueueDeadline: ContinuousClock.Instant,
            now: ContinuousClock.Instant,
            sampleRate: UInt32 = RTPAudioConstants.sampleRate
        ) -> Int {
            let duration = now.duration(to: enqueueDeadline)
            let components = duration.components
            let seconds =
                Double(components.seconds)
                + Double(components.attoseconds) / 1_000_000_000_000_000_000
            guard seconds > 0 else {
                return 0
            }
            let frames = ceil(seconds * Double(sampleRate))
            return frames < Double(Int.max) ? Int(frames) : Int.max
        }
    }

    enum SpatialRTCPDelayPolicy {
        static func effectivePlayoutDelay(
            configured: Duration,
            outputLatency: TimeInterval
        ) -> Duration {
            max(
                configured,
                .seconds(max(outputLatency, 0))
                    + .milliseconds(Int64(RTPAudioConstants.packetDurationMilliseconds))
            )
        }
    }

    enum SpatialRTCPReportValidation {
        static func reportsAreCompatible(
            background: TimedRTCPSenderReport,
            creatures: [TimedRTCPSenderReport],
            expectedCreatureCount: Int,
            now: ContinuousClock.Instant
        ) -> Bool {
            guard creatures.count == expectedCreatureCount,
                background.isFresh(at: now),
                creatures.allSatisfy({ $0.isFresh(at: now) })
            else {
                return false
            }

            let reports = [background.report] + creatures.map(\.report)
            guard let first = reports.first else {
                return false
            }
            return reports.dropFirst().allSatisfy {
                RTCPAudioTiming.mappingsAreCompatible(first, $0)
            }
        }
    }

    final class SpatialLiveAudioSource: @unchecked Sendable {
        private final class StreamState {
            var jitterBuffer: RTPAudioJitterBuffer
            private let capacity: Int
            let decoder: SpatialOpusDecoder
            var diagnostics: SpatialChannelDiagnostics
            var senderReports = RTCPReportCache()
            var packetArrivalTimes: [UInt32: ContinuousClock.Instant] = [:]

            init(channel: Int, capacity: Int) throws {
                self.capacity = capacity
                jitterBuffer = RTPAudioJitterBuffer(capacity: capacity)
                decoder = try SpatialOpusDecoder()
                diagnostics = SpatialChannelDiagnostics(channel: channel)
            }

            func resetForNewSource() throws {
                try decoder.reset()
                packetArrivalTimes.removeAll(keepingCapacity: true)
            }

            func recordArrival(
                for timestamp: UInt32,
                at instant: ContinuousClock.Instant
            ) {
                packetArrivalTimes[timestamp] = packetArrivalTimes[timestamp] ?? instant
                if packetArrivalTimes.count > capacity {
                    let oldest = packetArrivalTimes.min { first, second in
                        first.value < second.value
                    }?.key
                    if let oldest {
                        packetArrivalTimes.removeValue(forKey: oldest)
                    }
                }
            }
        }

        private enum GenerationTiming {
            case waiting
            case rtcp(planner: RTCPPlayoutPlanner, report: RTCPSenderReport)
            case arrivalFallback
        }

        private let queue = DispatchQueue(
            label: "io.opsnlops.CreatureConsole.SpatialLiveAudioSource",
            qos: .userInteractive
        )
        private let renderer: any SpatialLiveAudioRendering
        private let connection: SpatialListeningConnection
        #if os(macOS)
            private let multicastReceiver = SpatialMulticastReceiver()
        #endif
        private let relayReceiver = SpatialRelayReceiver()
        private let activeChannels: Set<Int>
        private let monitoringDelayFrames: Int
        private let commonPlayoutDelay: Duration
        private let onDiagnostics: @Sendable (SpatialStageDiagnostics) -> Void
        private var streams: [Int: StreamState] = [:]
        private var timer: DispatchSourceTimer?
        private var nextTimestamp: UInt32?
        private var generationTiming = GenerationTiming.waiting
        private var initialRTCPPlan: RTCPPlayoutPlan?
        private var diagnostics = SpatialStageDiagnostics()
        private var lastDiagnosticsDate = Date.distantPast
        private var isRunning = false
        private var isReconnecting = false
        private var outputWasStopped = false
        private var generations = SpatialPlaybackGenerations()
        private let logger = Logger(
            subsystem: "io.opsnlops.CreatureConsole", category: "SpatialLiveAudioSource")

        /// A cushion means this listener is somewhere else: smooth playback beats lockstep.
        private var isCushioned: Bool { connection.cushionFrames > 0 }

        init(
            renderer: any SpatialLiveAudioRendering,
            channels: Set<Int>,
            monitoringDelayMilliseconds: Int,
            commonPlayoutDelayMilliseconds: Int,
            connection: SpatialListeningConnection = .home,
            onDiagnostics: @escaping @Sendable (SpatialStageDiagnostics) -> Void
        ) throws {
            self.renderer = renderer
            self.connection = connection
            self.activeChannels = channels.filter { (1...16).contains($0) }
            self.monitoringDelayFrames =
                Int(RTPAudioConstants.sampleRate) * max(monitoringDelayMilliseconds, 10) / 1_000
            self.commonPlayoutDelay = .milliseconds(
                max(commonPlayoutDelayMilliseconds, 20)
            )
            self.onDiagnostics = onDiagnostics

            for channel in activeChannels.union([17]) {
                streams[channel] = try StreamState(
                    channel: channel, capacity: connection.jitterBufferCapacity)
            }
            diagnostics.channels = streams.values.map(\.diagnostics).sorted {
                $0.channel < $1.channel
            }
        }

        func start(transport: SpatialLiveTransport) throws {
            begin()
            try connect(transport)
        }

        /// Starts the playout clock. Separate from connecting so tests can supply the packets.
        func begin() {
            renderer.observeOutputChanges { [weak self] in
                self?.recoverOutput()
            }
            queue.sync {
                stopLocked(finalState: .stopped)
                diagnostics = SpatialStageDiagnostics(state: .starting)
                diagnostics.liveTimingMode = .waiting
                lastDiagnosticsDate = .distantPast
                nextTimestamp = nil
                generationTiming = .waiting
                initialRTCPPlan = nil
                generations = SpatialPlaybackGenerations()
                isReconnecting = false
                outputWasStopped = false
                isRunning = true
                publishDiagnostics(force: true)

                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(
                    deadline: .now(),
                    repeating: .milliseconds(2),
                    leeway: .milliseconds(1)
                )
                timer.setEventHandler { [weak self] in
                    self?.fillRenderer()
                }
                timer.resume()
                self.timer = timer
            }
        }

        func ingest(_ packet: SpatialReceivedPacket) {
            queue.async { [weak self] in
                self?.receive(packet)
            }
        }

        /// Restart output that the system stopped, after a route change or an interruption.
        /// `fillRenderer` notices that it is back and picks the stream up from there.
        func recoverOutput() {
            queue.async { [weak self] in
                guard let self, isRunning else {
                    return
                }
                do {
                    try renderer.recoverOutput()
                } catch {
                    // Expected while a call holds the audio session; the system tells us when
                    // it is over. Until then the session reads as paused.
                    logger.warning(
                        "Audio output did not restart: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
        }

        private func connect(_ transport: SpatialLiveTransport) throws {
            let onPacket: @Sendable (SpatialReceivedPacket) -> Void = { [weak self] packet in
                self?.ingest(packet)
            }
            let onError: @Sendable (String) -> Void = { [weak self] message in
                guard let self else {
                    return
                }
                queue.async { [weak self] in
                    self?.fail(message)
                }
            }

            do {
                switch transport {
                #if os(macOS)
                    case .multicast(let interface):
                        try multicastReceiver.start(
                            channels: activeChannels,
                            interface: interface,
                            onPacket: onPacket,
                            onError: onError
                        )
                #endif
                case .relay(let host, let port):
                    relayReceiver.start(
                        host: host,
                        port: port,
                        channels: activeChannels,
                        onPacket: onPacket,
                        onLinkChange: { [weak self] isConnected in
                            self?.linkChanged(isConnected: isConnected)
                        },
                        onError: onError
                    )
                }
            } catch {
                queue.sync {
                    stopLocked(finalState: .failed(error.localizedDescription))
                    publishDiagnostics(force: true)
                }
                throw error
            }

            queue.sync {
                guard isRunning else {
                    return
                }
                if diagnostics.state == .starting {
                    diagnostics.state = .waitingForAudio
                }
                publishDiagnostics(force: true)
            }
        }

        func stop() {
            queue.sync {
                stopLocked(finalState: .stopped)
                publishDiagnostics(force: true)
            }
            stopReceivers()
            renderer.pause()
        }

        private func stopLocked(finalState: SpatialStageConnectionState) {
            isRunning = false
            timer?.cancel()
            timer = nil
            nextTimestamp = nil
            generationTiming = .waiting
            initialRTCPPlan = nil
            diagnostics.state = finalState
        }

        private func receive(_ received: SpatialReceivedPacket) {
            guard isRunning, let stream = streams[received.channel] else {
                return
            }

            switch received.kind {
            case .rtp:
                guard let packet = OpusRTPParser.parse(received.data) else {
                    stream.diagnostics.invalidPackets += 1
                    return
                }

                stream.diagnostics.packetsReceived += 1
                stream.diagnostics.lastPacketDate = Date()
                guard !outputWasStopped else {
                    // Nobody can hear this, and a long call would otherwise hoard all of it.
                    return
                }
                let held = SpatialPlaybackGenerations.HeldPacket(
                    channel: received.channel, packet: packet, arrival: .now)
                if !isCushioned || generations.admit(held) {
                    insert(held)
                }
                updateRTCPValidity(at: .now)

            case .rtcp:
                guard let report = RTCPSenderReportParser.parse(received.data) else {
                    return
                }
                stream.senderReports.store(report, receivedAt: .now)
                diagnostics.rtcpReportsReceived += 1
                updateRTCPValidity(at: .now)
            }
        }

        private func insert(_ held: SpatialPlaybackGenerations.HeldPacket) {
            guard isRunning, let stream = streams[held.channel] else {
                return
            }
            let result = stream.jitterBuffer.insert(held.packet)
            if result == .newSynchronizationSource {
                do {
                    try stream.resetForNewSource()
                } catch {
                    fail("Unable to reset the Opus decoder: \(error.localizedDescription)")
                    return
                }
                if held.channel == RTPAudioConstants.backgroundMusicChannel, !restartTimeline() {
                    return
                }
            }
            if result == .inserted || result == .newSynchronizationSource {
                stream.recordArrival(for: held.packet.timestamp, at: held.arrival)
            }
        }

        private func playNextGeneration() {
            for held in generations.advance() {
                insert(held)
            }
        }

        private func linkChanged(isConnected: Bool) {
            queue.async { [weak self] in
                guard let self, isRunning else {
                    return
                }
                isReconnecting = !isConnected
                // Audio already received keeps playing either way.
                setPlaybackState(nextTimestamp == nil ? .waitingForAudio : .playing)
                publishDiagnostics(force: true)
            }
        }

        private func setPlaybackState(_ state: SpatialStageConnectionState) {
            diagnostics.state = isReconnecting ? .reconnecting : state
        }

        /// Playback is too far behind, or was stopped: drop the backlog and start again near the
        /// newest audio, keeping the cushion.
        private func skipToLive(background: StreamState) {
            if let newest = background.jitterBuffer.newestTimestamp {
                let keep = max(
                    connection.cushionFrames, Int(RTPAudioConstants.framesPerPacket))
                let resumeAt = newest &- UInt32(keep)
                for stream in streams.values {
                    stream.jitterBuffer.discard(before: resumeAt)
                }
            }
            restartTimeline()
        }

        @discardableResult
        private func restartTimeline() -> Bool {
            nextTimestamp = nil
            generationTiming = .waiting
            initialRTCPPlan = nil
            setPlaybackState(.waitingForAudio)
            diagnostics.liveTimingMode = .waiting
            diagnostics.rtcpStartLatenessMilliseconds = nil
            diagnostics.rtcpPlayoutDelayMilliseconds = nil
            diagnostics.rtcpLateFramesDropped = 0
            do {
                try renderer.reset(leadFrames: 0)
                return true
            } catch {
                fail("Audio output failed to restart: \(error.localizedDescription)")
                return false
            }
        }

        private func stopReceivers() {
            #if os(macOS)
                multicastReceiver.stop()
            #endif
            relayReceiver.stop()
        }

        private func fail(_ message: String) {
            guard isRunning else {
                return
            }
            stopLocked(finalState: .failed(message))
            stopReceivers()
            renderer.pause()
            publishDiagnostics(force: true)
        }

        private func fillRenderer() {
            guard isRunning, let background = streams[17] else {
                return
            }

            guard renderer.isOutputRunning else {
                outputWasStopped = true
                diagnostics.state = .paused
                publishDiagnostics()
                return
            }
            if outputWasStopped {
                outputWasStopped = false
                skipToLive(background: background)
            }

            if isCushioned {
                // The cushion ran dry, or this playback ended. Build it up again either way:
                // carrying on would race the creature lanes still arriving behind the music.
                if nextTimestamp != nil, renderer.queuedFrames == 0 {
                    nextTimestamp = nil
                    generationTiming = .waiting
                    setPlaybackState(.waitingForAudio)
                }
                let isFinished = nextTimestamp == nil && background.jitterBuffer.packetCount < 2
                if generations.hasPending, isFinished || generations.isOverfull {
                    playNextGeneration()
                }
            }

            if nextTimestamp == nil {
                startTimelineIfReady(background: background, now: .now)
            }

            guard var timestamp = nextTimestamp else {
                publishDiagnostics()
                return
            }

            if let newest = background.jitterBuffer.newestTimestamp,
                Int(Int32(bitPattern: newest &- timestamp)) > connection.maximumLagFrames
            {
                skipToLive(background: background)
                publishDiagnostics()
                return
            }

            let targetQueuedFrames = SpatialLiveBufferPolicy.targetQueuedFrames(
                requestedDelayFrames: monitoringDelayFrames,
                renderQuantumFrames: renderer.renderQuantumFrames
            )
            while renderer.queuedFrames < targetQueuedFrames {
                let nextPacketTimestamp = timestamp &+ RTPAudioConstants.framesPerPacket
                let backgroundPacket = background.jitterBuffer.takePacket(at: timestamp)
                let backgroundFEC = background.jitterBuffer.packet(at: nextPacketTimestamp)

                if backgroundPacket == nil, backgroundFEC == nil,
                    !background.jitterBuffer.hasPacket(after: timestamp)
                {
                    break
                }

                let backgroundDecoded = background.decoder.decode(
                    payload: backgroundPacket?.payload,
                    forwardErrorCorrectionPayload: backgroundFEC?.payload
                )
                record(backgroundDecoded, for: background)

                var creatureSamples: [Int: [Float]] = [:]
                for channel in activeChannels {
                    guard let stream = streams[channel] else {
                        continue
                    }
                    stream.jitterBuffer.discard(before: timestamp)
                    let packet = stream.jitterBuffer.takePacket(at: timestamp)
                    let fecPacket = stream.jitterBuffer.packet(at: nextPacketTimestamp)
                    let decoded = stream.decoder.decode(
                        payload: packet?.payload,
                        forwardErrorCorrectionPayload: fecPacket?.payload
                    )
                    record(decoded, for: stream)
                    creatureSamples[channel] = decoded.samples
                    stream.packetArrivalTimes.removeValue(forKey: timestamp)
                }

                let queuedFramesBeforeEnqueue = renderer.queuedFrames
                guard
                    renderer.enqueue(
                        creatureSamples: creatureSamples,
                        backgroundSamples: backgroundDecoded.samples,
                        frameCount: Int(RTPAudioConstants.framesPerPacket)
                    )
                else {
                    fail("The spatial audio output queue could not accept a complete frame.")
                    return
                }

                if let initialRTCPPlan {
                    let predictedPresentation = ContinuousClock.now.advanced(
                        by: .seconds(
                            Double(queuedFramesBeforeEnqueue)
                                / Double(RTPAudioConstants.sampleRate)
                                + renderer.outputPresentationLatency
                        )
                    )
                    diagnostics.rtcpStartLatenessMilliseconds =
                        durationSeconds(
                            initialRTCPPlan.presentationDeadline.duration(
                                to: predictedPresentation
                            )
                        ) * 1_000
                    self.initialRTCPPlan = nil
                }

                background.packetArrivalTimes.removeValue(forKey: timestamp)
                timestamp = nextPacketTimestamp
                nextTimestamp = nextPacketTimestamp
            }

            publishDiagnostics()
        }

        private func startTimelineIfReady(
            background: StreamState,
            now: ContinuousClock.Instant
        ) {
            guard let timestamp = background.jitterBuffer.earliestTimestamp(),
                let arrival = background.packetArrivalTimes[timestamp]
            else {
                return
            }

            if case .waiting = generationTiming {
                chooseTimingMode(
                    backgroundTimestamp: timestamp,
                    arrival: arrival,
                    now: now
                )
            }

            switch generationTiming {
            case .waiting:
                return

            case .rtcp(let planner, let report):
                guard
                    let plan = planner.plan(
                        report: report,
                        rtpTimestamp: timestamp,
                        queuedFrames: 0
                    )
                else {
                    generationTiming = .arrivalFallback
                    diagnostics.liveTimingMode = .arrivalFallback
                    startTimelineIfReady(background: background, now: now)
                    return
                }

                if RTCPAudioTiming.classifyEnqueue(plan, now: now) == .missed {
                    discardTimestamp(timestamp)
                    diagnostics.rtcpLateFramesDropped += 1
                    return
                }

                let leadFrames = SpatialRTCPPreroll.frameCount(
                    until: plan.enqueueDeadline,
                    now: now
                )
                do {
                    try renderer.reset(leadFrames: leadFrames)
                } catch {
                    fail("Audio output failed to start: \(error.localizedDescription)")
                    return
                }
                initialRTCPPlan = plan

            case .arrivalFallback:
                // A 512-frame Core Audio pull spans more than one 480-frame RTP packet.
                // Keep two packets available before fallback starts so the first callback
                // cannot insert a silent tail and stretch the stream.
                guard background.jitterBuffer.packetCount >= 2 else {
                    return
                }
                let fallbackEnqueueDeadline = arrival.advanced(
                    by: .seconds(
                        Double(monitoringDelayFrames + connection.cushionFrames)
                            / Double(RTPAudioConstants.sampleRate)
                    )
                )
                let leadFrames = SpatialRTCPPreroll.frameCount(
                    until: fallbackEnqueueDeadline,
                    now: now
                )
                do {
                    try renderer.reset(leadFrames: leadFrames)
                } catch {
                    fail("Audio output failed to start: \(error.localizedDescription)")
                    return
                }
            }

            nextTimestamp = timestamp
            setPlaybackState(.playing)
        }

        private func chooseTimingMode(
            backgroundTimestamp: UInt32,
            arrival: ContinuousClock.Instant,
            now: ContinuousClock.Instant
        ) {
            if isCushioned {
                generationTiming = .arrivalFallback
                diagnostics.liveTimingMode = .cushioned
                return
            }
            if let backgroundReport = compatibleBackgroundReport(at: now) {
                let outputLatency = renderer.outputPresentationLatency
                let effectivePlayoutDelay = SpatialRTCPDelayPolicy.effectivePlayoutDelay(
                    configured: commonPlayoutDelay,
                    outputLatency: outputLatency
                )
                let planner = RTCPPlayoutPlanner(
                    clockPair: .capture(),
                    commonPlayoutDelay: effectivePlayoutDelay,
                    outputLatency: .seconds(outputLatency)
                )
                if let plan = planner.plan(
                    report: backgroundReport.report,
                    rtpTimestamp: backgroundTimestamp,
                    queuedFrames: 0
                ),
                    RTCPAudioTiming.presentationDeadlineIsPlausible(
                        plan,
                        packetArrival: arrival,
                        commonPlayoutDelay: effectivePlayoutDelay
                    )
                {
                    generationTiming = .rtcp(
                        planner: planner,
                        report: backgroundReport.report
                    )
                    diagnostics.liveTimingMode = .rtcp
                    diagnostics.rtcpPlayoutDelayMilliseconds =
                        durationSeconds(effectivePlayoutDelay) * 1_000
                    return
                }
            }

            guard
                arrival.duration(to: now)
                    >= .milliseconds(10)
            else {
                return
            }
            generationTiming = .arrivalFallback
            diagnostics.liveTimingMode = .arrivalFallback
        }

        private func discardTimestamp(_ timestamp: UInt32) {
            let followingTimestamp = timestamp &+ RTPAudioConstants.framesPerPacket
            for stream in streams.values {
                stream.jitterBuffer.discard(before: followingTimestamp)
                stream.packetArrivalTimes.removeValue(forKey: timestamp)
            }
        }

        private func compatibleBackgroundReport(
            at now: ContinuousClock.Instant
        ) -> TimedRTCPSenderReport? {
            guard let background = streams[17],
                let backgroundSource = background.jitterBuffer.synchronizationSource,
                let backgroundReport = background.senderReports.report(for: backgroundSource),
                backgroundReport.isFresh(at: now)
            else {
                return nil
            }

            var creatureReports: [TimedRTCPSenderReport] = []
            creatureReports.reserveCapacity(activeChannels.count)
            for channel in activeChannels.sorted() {
                guard let stream = streams[channel],
                    let source = stream.jitterBuffer.synchronizationSource,
                    let report = stream.senderReports.report(for: source)
                else {
                    return nil
                }
                creatureReports.append(report)
            }

            guard
                SpatialRTCPReportValidation.reportsAreCompatible(
                    background: backgroundReport,
                    creatures: creatureReports,
                    expectedCreatureCount: activeChannels.count,
                    now: now
                )
            else {
                return nil
            }
            return backgroundReport
        }

        private func updateRTCPValidity(at now: ContinuousClock.Instant) {
            diagnostics.rtcpClockValid = compatibleBackgroundReport(at: now) != nil
        }

        private func record(
            _ decoded: (samples: [Float], kind: SpatialOpusDecoder.DecodeKind),
            for stream: StreamState
        ) {
            switch decoded.kind {
            case .forwardErrorCorrection:
                stream.diagnostics.fecFrames += 1
            case .packetLossConcealment, .silence:
                stream.diagnostics.concealedFrames += 1
            case .packet:
                break
            }
            let rootMeanSquare = SpatialAudioLevel.rootMeanSquare(of: decoded.samples)
            stream.diagnostics.level = max(rootMeanSquare, stream.diagnostics.level * 0.82)
        }

        private func publishDiagnostics(force: Bool = false) {
            let now = Date()
            guard force || now.timeIntervalSince(lastDiagnosticsDate) >= 0.1 else {
                return
            }
            lastDiagnosticsDate = now
            diagnostics.bufferedMilliseconds =
                Double(renderer.queuedFrames) / Double(RTPAudioConstants.sampleRate) * 1_000
            diagnostics.outputLatencyMilliseconds = renderer.outputPresentationLatency * 1_000
            diagnostics.outputUnderruns = renderer.outputUnderruns
            if isRunning {
                updateRTCPValidity(at: .now)
            }
            diagnostics.channels = streams.values.map(\.diagnostics).sorted {
                $0.channel < $1.channel
            }
            onDiagnostics(diagnostics)
        }

        private func durationSeconds(_ duration: Duration) -> TimeInterval {
            let components = duration.components
            return Double(components.seconds)
                + Double(components.attoseconds) / 1_000_000_000_000_000_000
        }
    }
#endif
