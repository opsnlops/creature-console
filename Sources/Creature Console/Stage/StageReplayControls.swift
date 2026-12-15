import Common
import SwiftUI

struct StageReplayControls: View {
    let replay: StageReplay
    @Binding var frame: Int
    let mix: StageReplayMix
    @State private var audio = StageReplayAudio()
    @State private var request: UUID?
    private var playing: Bool { request != nil }
    private var hasAudio: Bool {
        replay.metadata.multitrackAudio && !replay.metadata.soundFile.isEmpty
    }
    @State private var rate = 1.0
    private var last: Int { replay.frameCount - 1 }
    private var milliseconds: Int { Int(replay.metadata.millisecondsPerFrame) }

    private func seek(_ value: Int) {
        request = nil
        frame = min(last, max(0, value))
    }

    var body: some View {
        VStack(spacing: 6) {
            audioControls
            Slider(
                value: Binding(get: { Double(frame) }, set: { seek(Int($0)) }),
                in: 0...Double(max(last, 1)), step: 1
            )
            .disabled(last == 0)
            .accessibilityLabel("Frame")
            HStack {
                Button("Previous turn", systemImage: "backward.end.fill") {
                    seek(replay.turns.last { $0.frames.lowerBound < frame }?.frames.lowerBound ?? 0)
                }
                Button("Back one frame", systemImage: "backward.frame.fill") { seek(frame - 1) }
                Button(
                    playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill"
                ) {
                    if playing {
                        request = nil
                    } else {
                        if frame == last { frame = 0 }
                        request = UUID()
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(last == 0)
                Button("Forward one frame", systemImage: "forward.frame.fill") { seek(frame + 1) }
                Button("Next turn", systemImage: "forward.end.fill") {
                    seek(
                        replay.turns.first { $0.frames.lowerBound > frame }?.frames.lowerBound
                            ?? last)
                }
                Spacer()
                VStack(alignment: .trailing) {
                    Text("Frame \(frame) / \(last)")
                    Text("\(Double(frame * milliseconds)/1000, specifier: "%.3f") s")
                }.font(.caption).monospacedDigit()
                Picker("Speed", selection: $rate) {
                    Text("¼×").tag(0.25)
                    Text("½×").tag(0.5)
                    Text("1×").tag(1.0)
                }.labelsHidden().fixedSize()
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
        }
        .onChange(of: rate) { request = nil }
        .onChange(of: mix, initial: true) { old, new in
            audio.update(new)
            if playing, old.channels != new.channels { request = UUID() }
        }
        .task(id: request) {
            guard let token = request, !Task.isCancelled else { return }
            let timeline = StageReplayTimeline(
                milliseconds: milliseconds, count: replay.frameCount, rate: rate)
            let start = timeline.time(for: frame)
            @MainActor func advance(_ position: TimeInterval) {
                guard request == token, !Task.isCancelled else { return }
                let next = timeline.frame(at: position)
                if next > frame { frame = next }
            }

            var position = start
            if hasAudio {
                position = await audio.play(
                    soundFile: replay.metadata.soundFile, from: start,
                    timeline: timeline, advance: advance)
            }
            guard request == token, !Task.isCancelled else { return }
            // Motion still plays when there is no usable WAV or it ends before the last frame.
            await timeline.run(from: position, until: timeline.duration, advance: advance)
            if request == token, !Task.isCancelled { request = nil }
        }
    }

    @ViewBuilder
    private var audioControls: some View {
        if hasAudio && !mix.channels.isEmpty {
            HStack {
                Button(
                    audio.muted ? "Unmute preview" : "Mute preview",
                    systemImage: audio.muted || audio.volume == 0
                        ? "speaker.slash.fill" : "speaker.wave.2.fill"
                ) { audio.muted.toggle() }
                .labelStyle(.iconOnly)
                Slider(value: $audio.volume, in: 0...1)
                    .frame(maxWidth: 110)
                    .accessibilityLabel("Preview volume")
                    .onChange(of: audio.volume) { audio.muted = false }
                Spacer()
                if playing && audio.loading {
                    ProgressView().controlSize(.small)
                    Text("Loading audio…")
                } else {
                    Text("Spatial audio · Camera")
                }
            }
            .font(.caption)
            .controlSize(.small)
            if let failure = audio.failure {
                Text("Motion only. \(failure)").font(.caption).foregroundStyle(.orange)
            } else if mix.skipped > 0 {
                Text("Some heads have missing or duplicate audio channels.")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else {
            Text(
                hasAudio
                    ? "Motion only. No unique voice channels."
                    : "Motion only. No multitrack recording."
            )
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}
