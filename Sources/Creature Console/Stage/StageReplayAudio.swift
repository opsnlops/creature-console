import Common
import Foundation
import Observation

/// Route only the heads visible in the preview. Older render snapshots can carry geometry
/// alone, in which case the editor still knows the creature's lane and mix.
struct StageReplayMix: Equatable {
    let stage: Stage
    let channels: Set<Int>
    let skipped: Int

    init(editor: Stage, placements: [StagePlacement]) {
        let candidates = placements.map { placement in
            var p = placement
            if p.audioChannel == 0,
                let original = editor.placements.first(where: {
                    $0.id.lowercased() == p.id.lowercased()
                })
            {
                p.audioChannel = original.audioChannel
                p.gain = original.gain
                p.isMuted = original.isMuted
            }
            return p
        }
        // A duplicated lane has no unambiguous position. Omit both copies.
        let lanes = Dictionary(grouping: candidates, by: \.audioChannel)
        var mix = editor
        mix.placements = candidates.filter {
            (1...16).contains($0.audioChannel) && lanes[$0.audioChannel]?.count == 1
        }
        stage = mix
        channels = Set(mix.placements.map(\.audioChannel))
        skipped = placements.count - mix.placements.count
    }
}

struct StageReplayTimeline {
    let milliseconds: Int
    let count: Int
    let rate: Double

    var duration: TimeInterval { time(for: count) }

    func time(for frame: Int) -> TimeInterval {
        Double(frame * milliseconds) / 1000
    }

    func frame(at time: TimeInterval) -> Int {
        min(count - 1, max(0, Int((time * 1000 / Double(milliseconds)).nextUp)))
    }

    /// Use absolute deadlines for silent motion and for the final buffer in the output device.
    @MainActor
    func run(
        from start: TimeInterval, until end: TimeInterval,
        advance: @MainActor (TimeInterval) -> Void
    )
        async
    {
        let origin = ContinuousClock.now
        var position = start
        while position < end && !Task.isCancelled {
            let next = min(end, time(for: frame(at: position) + 1))
            let deadline = origin + Duration.seconds((next - start) / rate)
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            let elapsed = origin.duration(to: .now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            position = min(end, max(next, start + seconds * rate))
            advance(position)
        }
    }
}

@MainActor
@Observable
final class StageReplayAudio {
    private(set) var loading = false
    private(set) var failure: String?
    var volume: Float = 1 { didSet { applyVolume() } }
    var muted = false { didSet { applyVolume() } }

    @ObservationIgnored private var renderer: SpatialAudioRenderer?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var mix: StageReplayMix?

    private func applyVolume() {
        renderer?.setMasterVolume(muted ? 0 : volume)
    }

    func update(_ mix: StageReplayMix) {
        if self.mix?.channels == mix.channels {
            renderer?.update(stage: mix.stage)
        }
        self.mix = mix
    }

    /// Source position already excludes buffered samples. Hardware latency is measured in
    /// wall seconds, while frame selection uses seconds in the original recording.
    static func presentationTime(_ state: SpatialStageDiagnostics, rate: Double) -> TimeInterval {
        max(0, state.simulationPosition - state.outputLatencyMilliseconds * rate / 1000)
    }

    /// One instance per animation. Keep its WAV for subsequent seeks, but make a fresh
    /// graph on each play so no queued samples or reverb survive a jump.
    func play(
        soundFile: String, from start: TimeInterval, timeline: StageReplayTimeline,
        advance: @MainActor (TimeInterval) -> Void
    ) async -> TimeInterval {
        let rate = timeline.rate
        failure = nil
        var position = start
        guard let lanes = mix?.channels, !lanes.isEmpty else { return position }
        do {
            let url: URL
            if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                url = fileURL
            } else {
                loading = true
                url = try await SpatialSimulationCache.shared.download(soundFile: soundFile)
                try Task.checkCancellation()
                fileURL = url
            }
            loading = false
            guard let mix, mix.channels == lanes else { return position }
            #if os(iOS)
                try SpatialAudioSession.configureForPlayback()
            #endif
            let output = try SpatialAudioRenderer(
                channels: lanes,
                headTrackingEnabled: UserDefaults.standard.bool(
                    forKey: "spatialHeadTrackingEnabled"),
                playbackRate: Float(rate))
            output.update(stage: mix.stage)
            let (updates, continuation) = AsyncStream<SpatialStageDiagnostics>.makeStream(
                bufferingPolicy: .bufferingNewest(1))
            let source = try SpatialSimulationAudioSource(
                renderer: output, fileURL: url, channels: lanes, diagnosticsInterval: 0.01
            ) { continuation.yield($0) }
            renderer = output
            applyVolume()
            defer {
                continuation.finish()
                source.stop()
                if renderer === output { renderer = nil }
            }
            source.start(looping: false, from: start)
            for await state in updates {
                try Task.checkCancellation()
                if case .failed(let message) = state.state {
                    failure = message
                    break
                }
                position = max(position, Self.presentationTime(state, rate: rate))
                advance(position)
                if position >= timeline.duration { break }
                if state.state == .stopped {
                    // The source has drained, but the device still owns its last buffer.
                    // Retain the graph while the transport advances through that tail.
                    let end = min(timeline.duration, state.simulationDuration)
                    await timeline.run(from: position, until: end, advance: advance)
                    position = max(position, end)
                    break
                }
            }
        } catch {
            if !Task.isCancelled {
                loading = false
                failure = error.localizedDescription
            }
        }
        return position
    }
}
