import AVFAudio
import AudioToolbox
import Common
import Foundation
import Testing

@testable import Creature_Console

@MainActor
@Suite("3D stage replay")
struct StageReplayAudioTests {
    @Test("A geometry-only snapshot uses the editor's lane and gain at the displayed position")
    func snapshotRouting() {
        var editor = Stage.mock()
        editor.placements[1].gain = 1.4
        editor.placements[1].isMuted = true
        let snapshot = StagePlacement(
            creatureID: editor.placements[1].id.uppercased(), x: 0.715, z: -1.935)
        let mix = StageReplayMix(editor: editor, placements: [snapshot])
        #expect(mix.channels == [2])
        #expect(mix.stage.placements.first?.position == snapshot.position)
        #expect(mix.stage.placements.first?.gain == 1.4)
        #expect(mix.stage.placements.first?.isMuted == true)
        #expect(mix.stage.audio == editor.audio)
        #expect(editor.placements[1].position != snapshot.position)
    }

    @Test("Ambiguous lanes and the music channel are never positioned as voices")
    func duplicateChannels() {
        let stage = Stage.mock()
        let placements =
            stage.placements + [
                StagePlacement(creatureID: "duplicate", audioChannel: 1, x: 1, z: 0),
                StagePlacement(creatureID: "unassigned", x: 1, z: 0),
                StagePlacement(creatureID: "music", audioChannel: 17, x: 1, z: 0),
            ]
        let mix = StageReplayMix(editor: stage, placements: placements)
        #expect(mix.skipped == 4)
        #expect(mix.stage.placements == [stage.placements[1]])
    }

    @Test(
        "Workbench frame times and device latency follow source time", arguments: [1.0, 0.5, 0.25])
    func timing(rate: Double) {
        let timeline = StageReplayTimeline(milliseconds: 20, count: 944, rate: rate)
        #expect(timeline.duration == 18.88)
        #expect((0..<944).allSatisfy { timeline.frame(at: timeline.time(for: $0)) == $0 })
        #expect(timeline.frame(at: 16.199) == 809)
        #expect(timeline.frame(at: 19) == 943)
        var diagnostics = SpatialStageDiagnostics()
        diagnostics.outputLatencyMilliseconds = 100
        #expect(StageReplayAudio.presentationTime(diagnostics, rate: rate) == 0)
        diagnostics.simulationPosition = 16.2 + 0.1 * rate
        let audible = StageReplayAudio.presentationTime(diagnostics, rate: rate)
        #expect(timeline.frame(at: audible) == 810)
    }

    @Test("A jump starts with the requested voice and music samples, without a frame-zero pre-roll")
    func startAtOffset() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let layout = try #require(
            AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 17))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1200))
        buffer.frameLength = 1200
        let data = try #require(buffer.floatChannelData)
        for channel in 0..<17 {
            for i in 0..<1200 { data[channel][i] = i >= 960 ? Float(channel + 1) / 32 : 0 }
        }
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
        file.close()
        let (updates, continuation) = AsyncStream<SpatialStageDiagnostics>.makeStream()
        let source = try SpatialSimulationAudioSource(
            renderer: OffsetRenderer(), fileURL: url, channels: [2]
        ) { state in
            continuation.yield(state)
            if state.state != .playing { continuation.finish() }
        }
        defer { source.stop() }
        source.start(looping: false, from: 0.02)
        var iterator = updates.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.simulationPosition == 0.02)
        let last = await iterator.next()
        #expect(last?.state == .stopped)
        #expect(last?.simulationPosition == 0.025)
    }

    @Test(
        "Moving a head during offline playback moves its audio across the camera",
        arguments: [Float(1), 0.5, 0.25])
    func moveEmitter(rate: Float) throws {
        let engine = AVAudioEngine()
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 1024)
        let renderer = try SpatialAudioRenderer(channels: [2], playbackRate: rate, engine: engine)
        let block = try #require(AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 1024))
        let voice = (0..<48000).map { Float(sin(Double($0) * 0.1)) * 0.25 }
        let silence = [Float](repeating: 0, count: voice.count)
        #expect(
            renderer.enqueue(
                creatureSamples: [2: voice], backgroundSamples: silence, frameCount: voice.count))
        let stage = Stage.mock()
        func levels(at x: Float) throws -> (left: Float, right: Float) {
            var head = stage.placements[1]
            head.x = x
            head.z = -0.3
            renderer.update(stage: StageReplayMix(editor: stage, placements: [head]).stage)
            for _ in 0..<16 {
                let result = try engine.renderOffline(1024, to: block)
                try #require(result == .success)
            }
            let samples = try #require(block.floatChannelData)
            func level(_ channel: Int) -> Float {
                SpatialAudioLevel.rootMeanSquare(
                    of: Array(
                        UnsafeBufferPointer(start: samples[channel], count: Int(block.frameLength)))
                )
            }
            return (level(0), level(1))
        }
        let left = try levels(at: -1)
        let right = try levels(at: 1)
        #expect(left.left > left.right)
        #expect(right.right > right.left)
        #expect(abs((voice.count - renderer.queuedFrames) - Int(32768 * rate)) < 1024)
    }
}

private struct OffsetRenderer: SpatialSimulationAudioRendering {
    var queuedFrames: Int { 0 }
    var outputPresentationLatency: TimeInterval { 0 }
    func reset(leadFrames: Int, resumeAfterReset: Bool) throws {}
    func pause() {}
    func resume() throws {}
    func enqueue(creatureSamples: [Int: [Float]], backgroundSamples: [Float], frameCount: Int)
        -> Bool
    {
        frameCount == 240 && creatureSamples.keys.sorted() == [2]
            && creatureSamples[2]?.first == 2.0 / 32 && backgroundSamples.first == 17.0 / 32
    }
}
