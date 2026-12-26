#if os(macOS)

    import AVFAudio
    import Common
    import Foundation
    import Network
    import Synchronization
    import Testing

    @testable import Creature_Console

    @Suite("Mono downmix")
    struct SpatialMonoDownmixTests {
        @Test("sums every creature and the music at their stage gains")
        func appliesGains() {
            var gains = SpatialMixGains()
            gains.lanes = [1: 1.5, 2: 0.5]
            gains.music = 0.5
            let mix = SpatialMonoDownmix.mix(
                creatureSamples: [1: [0.2, 0], 2: [0.2, -0.4]],
                backgroundSamples: [0.1, 0.1],
                gains: gains)
            #expect(abs(mix[0] - 0.45) < 0.0001)
            #expect(abs(mix[1] + 0.15) < 0.0001)
        }

        @Test("leaves muted creatures out")
        func honorsMutes() {
            var gains = SpatialMixGains()
            gains.mutedLanes = [1]
            let mix = SpatialMonoDownmix.mix(
                creatureSamples: [1: [0.5], 2: [0.25]], backgroundSamples: [0], gains: gains)
            #expect(mix == [0.25])
        }

        @Test("a loud pile-up stays inside full scale, in order")
        func roundsOffPeaks() {
            var gains = SpatialMixGains()
            gains.lanes = [1: 1.5, 2: 1.5]
            let mix = SpatialMonoDownmix.mix(
                creatureSamples: [1: [0.3, 0.4, -0.4], 2: [0.3, 0.4, -0.4]],
                backgroundSamples: [0, 0, 0], gains: gains)
            #expect(mix[0] > 0.8 && mix[0] < mix[1])
            #expect(mix[1] < 1)
            #expect(mix[2] == -mix[1])
        }

        @Test("a creature far to one side is equally loud in both ears")
        func rendersCentered() throws {
            let engine = AVAudioEngine()
            let stereo = try #require(
                AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 1024)
            let renderer = try SpatialAudioRenderer(
                channels: [2], outputMode: .mono, engine: engine)
            var stage = Stage.mock()
            stage.placements[1].x = -3
            stage.placements[1].isMuted = false
            renderer.update(stage: stage)
            let voice = (0..<48000).map { Float(sin(Double($0) * 0.1)) * 0.25 }
            #expect(
                renderer.enqueue(
                    creatureSamples: [2: voice],
                    backgroundSamples: [Float](repeating: 0, count: voice.count),
                    frameCount: voice.count))

            let block = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 1024))
            for _ in 0..<8 {
                try #require(try engine.renderOffline(1024, to: block) == .success)
            }
            let samples = try #require(block.floatChannelData)
            let ears = (0..<2).map {
                SpatialAudioLevel.rootMeanSquare(
                    of: Array(UnsafeBufferPointer(start: samples[$0], count: 1024)))
            }
            #expect(ears[0] > 0.05)
            #expect(abs(ears[0] - ears[1]) < 0.0001)
        }
    }

    @Suite("Playback generations")
    struct SpatialPlaybackGenerationsTests {
        @Test("holds the next playback until the current one is done")
        func holdsNextPlayback() {
            var generations = SpatialPlaybackGenerations()
            let admitted = [(1, 10), (17, 11), (1, 20), (17, 21), (1, 30)].map {
                generations.admit(held(channel: $0.0, source: $0.1))
            }
            #expect(admitted == [true, true, false, false, false])

            let second = generations.advance().map(\.packet.synchronizationSource)
            #expect(second == [20, 21])
            let continues = generations.admit(held(channel: 17, source: 21))
            #expect(continues)
            let third = generations.advance().map(\.packet.synchronizationSource)
            #expect(third == [30])
            #expect(!generations.hasPending)
            let none = generations.advance()
            #expect(none.isEmpty)
        }

        @Test("reports when too much is waiting")
        func reportsOverfull() {
            var generations = SpatialPlaybackGenerations(maximumHeldPackets: 1)
            _ = generations.admit(held(channel: 17, source: 1))
            _ = generations.admit(held(channel: 17, source: 2))
            #expect(!generations.isOverfull)
            _ = generations.admit(held(channel: 17, source: 2))
            #expect(generations.isOverfull)
            _ = generations.advance()
            #expect(!generations.isOverfull)
        }

        private func held(channel: Int, source: UInt32) -> SpatialPlaybackGenerations.HeldPacket {
            .init(
                channel: channel,
                packet: OpusRTPPacket(
                    sequenceNumber: 0, timestamp: 0, synchronizationSource: source, payload: Data()),
                arrival: .now)
        }
    }

    @Suite("Listening connection")
    struct SpatialListeningConnectionTests {
        @Test(
            "packets survive until playback can notice it is behind",
            arguments: SpatialListeningConnection.allCases)
        func bufferOutlastsLag(connection: SpatialListeningConnection) {
            let depth = connection.jitterBufferCapacity * Int(RTPAudioConstants.framesPerPacket)
            #expect(depth > connection.maximumLagFrames)
            #expect(connection.maximumLagFrames > connection.cushionFrames)
        }

        @Test("reconnects back off and level out")
        func reconnectBackoff() {
            let delays = (0..<6).map(SpatialRelayReceiver.reconnectDelay(afterFailures:))
            #expect(delays == [0.5, 1, 2, 4, 5, 5])
        }
    }

    /// Real-time runs of the live pipeline against a fake output that plays at 48 kHz.
    @Suite("Remote live playback", .serialized)
    struct RemoteLivePlaybackTests {
        @Test("a new playback does not cut off the end of the one before it")
        func finishesEachPlayback() async throws {
            let output = ClockedOutput()
            let source = try makeSource(output, connection: .away)
            defer { source.stop() }
            source.begin()
            send(packets: 30, source: 100, to: source)
            send(packets: 20, source: 200, to: source)

            #expect(await eventually { output.packetsPlayed >= 50 })
            #expect(output.packetsPlayed == 50)
        }

        @Test("the cushion holds audio back before it starts")
        func waitsForCushion() async throws {
            let output = ClockedOutput()
            let source = try makeSource(output, connection: .away)
            defer { source.stop() }
            source.begin()
            send(packets: 30, source: 100, to: source)

            #expect(await eventually { output.packetsPlayed > 0 })
            #expect(output.largestLeadFrames > 48 * 300)
            #expect(output.largestLeadFrames <= 48 * 410)
        }

        @Test(
            "a stall longer than the jitter buffer skips ahead instead of going silent",
            arguments: [SpatialListeningConnection.home, .away])
        func recoversFromLongStall(connection: SpatialListeningConnection) async throws {
            let output = ClockedOutput()
            let updates = Mutex(SpatialStageDiagnostics())
            let source = try makeSource(output, connection: connection) { new in
                updates.withLock { $0 = new }
            }
            defer { source.stop() }
            source.begin()
            send(packets: 10, source: 100, to: source)
            #expect(await eventually { output.packetsPlayed >= 5 })

            // Four seconds arrive at once, and then the stream carries on in real time.
            send(packets: 400, from: 10, source: 100, to: source)
            for index in 410..<510 {
                send(packets: 1, from: index, source: 100, to: source)
                try await Task.sleep(for: .milliseconds(10))
            }
            let concealedBefore = concealed(updates.withLock { $0 })
            for index in 510..<560 {
                send(packets: 1, from: index, source: 100, to: source)
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await eventually { updates.withLock { $0.state } == .playing || output.isDry })
            #expect(concealed(updates.withLock { $0 }) - concealedBefore < 10)
            #expect(output.packetsPlayed > 60)
        }

        @Test("playback resumes when stopped output comes back")
        func recoversOutput() async throws {
            let output = ClockedOutput()
            let states = Mutex<[SpatialStageConnectionState]>([])
            let source = try makeSource(output, connection: .away) { new in
                states.withLock { $0.append(new.state) }
            }
            defer { source.stop() }
            source.begin()
            output.stopUnexpectedly()
            #expect(await eventually { states.withLock { $0.last } == .paused })
            // Missed while nothing could play, so it must not be heard afterwards.
            send(packets: 20, source: 900, to: source)

            output.announceChange()
            #expect(await eventually { states.withLock { $0.last } == .waitingForAudio })
            send(packets: 20, source: 100, to: source)
            #expect(await eventually { output.packetsPlayed >= 20 && output.isDry })
            #expect(output.packetsPlayed == 20)
        }

        @Test("a dropped relay connection is picked up again")
        func reconnects() async throws {
            let relay = try await DroppingRelay()
            defer { relay.stop() }
            let output = ClockedOutput()
            let states = Mutex<[SpatialStageConnectionState]>([])
            let source = try makeSource(output, connection: .away) { new in
                states.withLock { $0.append(new.state) }
            }
            defer { source.stop() }
            try source.start(transport: .relay(host: "127.0.0.1", port: relay.port))

            #expect(await eventually { relay.connections == 1 })
            relay.dropCurrent()
            #expect(await eventually { states.withLock { $0.contains(.reconnecting) } })
            #expect(await eventually { relay.connections == 2 })
            #expect(await eventually { states.withLock { $0.last } == .waitingForAudio })
        }

        // MARK: - Helpers

        private func makeSource(
            _ output: ClockedOutput, connection: SpatialListeningConnection,
            onDiagnostics: @escaping @Sendable (SpatialStageDiagnostics) -> Void = { _ in }
        ) throws -> SpatialLiveAudioSource {
            try SpatialLiveAudioSource(
                renderer: output, channels: [1], monitoringDelayMilliseconds: 10,
                commonPlayoutDelayMilliseconds: 20, connection: connection,
                onDiagnostics: onDiagnostics)
        }

        private func concealed(_ diagnostics: SpatialStageDiagnostics) -> Int {
            diagnostics.channels.reduce(0) { $0 + Int($1.concealedFrames) }
        }

        private func send(
            packets: Int, from first: Int = 0, source: UInt32, to live: SpatialLiveAudioSource
        ) {
            for index in first..<(first + packets) {
                for channel in [1, 17] {
                    live.ingest(
                        SpatialReceivedPacket(
                            channel: channel, kind: .rtp,
                            data: rtp(index: index, source: source + UInt32(channel))))
                }
            }
        }

        /// A 10 ms mono Opus frame of silence behind a plain RTP header.
        private func rtp(index: Int, source: UInt32) -> Data {
            var data = Data([0x80, RTPAudioConstants.opusPayloadType])
            let timestamp = UInt32(index) * RTPAudioConstants.framesPerPacket
            withUnsafeBytes(of: UInt16(index).bigEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: timestamp.bigEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: source.bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: [0xF0, 0xFF, 0xFE])
            return data
        }

        private func eventually(
            within limit: Duration = .seconds(10), _ condition: () -> Bool
        ) async -> Bool {
            let deadline = ContinuousClock.now.advanced(by: limit)
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }
    }

    /// Consumes queued frames at 48 kHz without any audio hardware.
    private final class ClockedOutput: SpatialLiveAudioRendering {
        private struct State {
            var queued = 0
            var drainedAt = ContinuousClock.now
            var isRunning = true
            var packetsPlayed = 0
            var largestLead = 0
            var onChange: (@Sendable () -> Void)?

            mutating func drain() {
                let now = ContinuousClock.now
                let frames = Int(drainedAt.duration(to: now) / .microseconds(1)) * 48 / 1_000
                guard frames > 0 else { return }
                queued = isRunning ? max(0, queued - frames) : queued
                drainedAt = now
            }
        }

        private let state = Mutex(State())

        var packetsPlayed: Int { state.withLock { $0.packetsPlayed } }
        var largestLeadFrames: Int { state.withLock { $0.largestLead } }
        var isDry: Bool { queuedFrames == 0 }
        var queuedFrames: Int {
            state.withLock {
                $0.drain()
                return $0.queued
            }
        }
        var outputPresentationLatency: TimeInterval { 0 }
        var renderQuantumFrames: Int { 480 }
        var outputUnderruns: UInt64 { 0 }
        var isOutputRunning: Bool { state.withLock { $0.isRunning } }

        func stopUnexpectedly() { state.withLock { $0.isRunning = false } }
        func announceChange() { state.withLock { $0.onChange }?() }
        func observeOutputChanges(_ handler: @escaping @Sendable () -> Void) {
            state.withLock { $0.onChange = handler }
        }
        func recoverOutput() throws { state.withLock { $0.isRunning = true } }

        func reset(leadFrames: Int, resumeAfterReset: Bool) throws {
            state.withLock {
                $0.queued = leadFrames
                $0.drainedAt = .now
                $0.isRunning = resumeAfterReset
                $0.largestLead = max($0.largestLead, leadFrames)
            }
        }

        func enqueue(creatureSamples: [Int: [Float]], backgroundSamples: [Float], frameCount: Int)
            -> Bool
        {
            state.withLock {
                $0.drain()
                $0.queued += frameCount
                $0.packetsPlayed += 1
            }
            return true
        }

        func pause() { state.withLock { $0.isRunning = false } }
        func resume() throws { state.withLock { $0.isRunning = true } }
    }

    /// A loopback relay that accepts viewers and hangs up on request.
    private final class DroppingRelay: Sendable {
        private let listener: NWListener
        private let box: AcceptedBox
        let port: UInt16

        init() async throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            let queue = DispatchQueue(label: "DroppingRelay")
            let (ports, continuation) = AsyncStream<UInt16>.makeStream()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    continuation.yield(listener.port?.rawValue ?? 0)
                    continuation.finish()
                case .failed, .cancelled: continuation.finish()
                default: break
                }
            }
            let box = AcceptedBox()
            listener.newConnectionHandler = { connection in
                box.append(connection)
                connection.start(queue: queue)
            }
            self.box = box
            listener.start(queue: queue)
            var iterator = ports.makeAsyncIterator()
            port = try #require(await iterator.next())
        }

        var connections: Int { box.count }
        func dropCurrent() { box.dropLast() }
        func stop() { listener.cancel() }
    }

    private final class AcceptedBox: Sendable {
        private let connections = Mutex<[NWConnection]>([])
        var count: Int { connections.withLock { $0.count } }
        func append(_ connection: NWConnection) { connections.withLock { $0.append(connection) } }
        func dropLast() { connections.withLock { $0.last }?.cancel() }
    }

#endif
