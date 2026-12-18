import Common
import SwiftUI

/// The simulator holds value snapshots. It has no StageStore, save action or playback client.
struct StageAimDebugger: View {
    let stage: Stage
    let creatures: [Creature]
    let animations: [AnimationMetadata]
    let unsaved: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String
    @State private var animationID: String?
    @State private var replay: StageReplay?
    @State private var failure: String?
    @State private var frame = 0
    @State private var speakerID: String?
    @State private var useSnapshot = true
    @State private var setback: Float = 0
    @State private var trial: [String: StagePlacement] = [:]
    @State private var overrides: [String: GazeConfig] = [:]

    init(
        stage: Stage, creatures: [Creature], animations: [AnimationMetadata],
        selectedID: String?, unsaved: Bool
    ) {
        self.stage = stage
        self.creatures = creatures
        self.animations = animations
        self.unsaved = unsaved
        _selected = State(initialValue: selectedID ?? stage.placements.first?.id ?? "")
    }

    private var snapshot: [StagePlacement]? {
        guard let saved = replay?.metadata.sourceStagePlacements, !saved.isEmpty else { return nil }
        return saved
    }

    private var base: [StagePlacement] {
        useSnapshot ? snapshot ?? stage.placements : stage.placements
    }

    private var layout: [StagePlacement] { base.map { trial[$0.id] ?? $0 } }

    private var maximumSetback: Float {
        max(0, StageLimits.coordinateLimit + (layout.map(\.z).min() ?? 0))
    }

    private var placements: [StagePlacement] {
        let distance = min(setback, maximumSetback)
        return layout.map { p in
            var shifted = p
            shifted.z -= distance
            return shifted
        }
    }

    private func creature(_ id: String) -> Creature? {
        creatures.first { $0.id.lowercased() == id.lowercased() }
    }

    private var activeSpeaker: String? {
        speakerID ?? replay?.speaker(at: frame)
    }

    private var heads: [StageHead] {
        let cast = placements
        let speakerKey = activeSpeaker?.lowercased()
        let speaker = cast.first { $0.id.lowercased() == speakerKey }
        return cast.map { p in
            let record = creature(p.id)
            let speaking = p.id == speaker?.id
            let target =
                animationID == nil && speakerID == nil
                ? SIMD3<Float>.zero : StageAim.target(for: p, speaker: speaker)
            let sample = replay?.frame(for: p.id, at: frame)
            let aim = StageAim(
                placement: p, creature: record, target: target,
                frame: sample, preview: animationID == nil,
                configuration: overrides[p.id])
            return StageHead(
                placement: p, creature: record, aim: aim,
                isSpeaker: speaking, isSelected: p.id == selected,
                missingFrame: replay != nil && sample == nil)
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let wide = proxy.size.width >= 760
                let layout =
                    wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                let cast = heads
                let mix = StageReplayMix(editor: stage, placements: cast.map(\.placement))
                layout {
                    VStack(spacing: 10) {
                        StageAimViewport(
                            heads: cast, preview: animationID == nil, selected: $selected)
                        if let replay {
                            StageReplayControls(replay: replay, frame: $frame, mix: mix)
                                .id(replay.metadata.id)
                        }
                    }
                    .padding()
                    .frame(height: wide ? nil : proxy.size.height * 0.54)
                    Divider()
                    inspector(cast, mix: mix)
                        .frame(width: wide ? 345 : nil)
                }
            }
            .navigationTitle("3D preview · \(stage.title)")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
            .frame(minWidth: 900, idealWidth: 1100, minHeight: 620, idealHeight: 740)
        #endif
        .task(id: animationID) {
            guard let id = animationID else { return }
            let result = await CreatureServerClient.shared.getAnimation(animationId: id)
            guard !Task.isCancelled, animationID == id else { return }
            switch result {
            case .success(let animation):
                let loaded = await Self.index(animation, creatures: creatures)
                guard !Task.isCancelled, animationID == id else { return }
                guard loaded.frameCount > 0, loaded.metadata.millisecondsPerFrame > 0 else {
                    failure = "This animation has no timed creature frames."
                    return
                }
                replay = loaded
            case .failure(let error): failure = error.localizedDescription
            }
        }
        .onChange(of: base) {
            trial = [:]
            if !base.contains(where: { $0.id == selected }) { selected = base.first?.id ?? "" }
            if !base.contains(where: { $0.id == speakerID }) { speakerID = nil }
            setback = min(setback, maximumSetback)
        }
    }

    @concurrent
    private static func index(_ animation: Common.Animation, creatures: [Creature]) async
        -> StageReplay
    {
        StageReplay(animation: animation, creatures: creatures)
    }

    private func choose(_ id: String?) {
        replay = nil
        failure = nil
        frame = 0
        speakerID = nil
        animationID = id
    }

    private func placementSlider(
        _ name: String, _ p: StagePlacement,
        _ field: WritableKeyPath<StagePlacement, Float>
    ) -> some View {
        let distance = min(setback, maximumSetback)
        let limit: Float = field == \.yaw ? 180 : StageLimits.coordinateLimit
        let upper = field == \.z ? limit - distance : limit
        let value = Binding<Float>(
            get: { p[keyPath: field] },
            set: { updated in
                var edited = p
                edited[keyPath: field] = updated
                edited.z += distance
                trial[p.id] = edited
            })
        return VStack(alignment: .leading) {
            Text(name).font(.caption)
            if upper > -limit {
                Slider(value: value, in: -limit...upper)
                    .accessibilityLabel(name)
            }
        }
    }

    private func inspector(_ cast: [StageHead], mix: StageReplayMix) -> some View {
        Form {
            Section("Motion") {
                // A closure, not `set: choose`: Xcode 26.6's compiler crashes building the
                // @isolated(any) thunk for a method passed as the setter (#343).
                Picker("Source", selection: Binding(get: { animationID }, set: { choose($0) })) {
                    Text("Static aim").tag(String?.none)
                    ForEach(animations) { animation in
                        Text(animation.title.isEmpty ? animation.id : animation.title).tag(
                            Optional(animation.id))
                    }
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if animationID != nil && replay == nil {
                    ProgressView("Reading tracks…")
                }
                if snapshot != nil {
                    Picker("Layout", selection: $useSnapshot) {
                        Text("Rendered").tag(true)
                        Text("Editor").tag(false)
                    }
                } else if let replay {
                    let stale = (replay.metadata.sourceStageUpdatedAt ?? 0) < (stage.updatedAt ?? 0)
                    Text(
                        stale || unsaved
                            ? "Layout changed since render. Using editor positions."
                            : "Using editor positions. No layout snapshot in this render."
                    )
                    .foregroundStyle(stale || unsaved ? Color.orange : .secondary).font(.caption)
                }
                Picker("Speaker", selection: $speakerID) {
                    Text(replay == nil ? "All face camera" : "Infer from mouth").tag(String?.none)
                    ForEach(cast) { head in Text(head.name).tag(Optional(head.id)) }
                }
                if let speaker = cast.first(where: \.isSpeaker) {
                    Label("\(speaker.name) → Camera · You", systemImage: "video.fill")
                        .foregroundStyle(.orange)
                } else if replay != nil {
                    Text(activeSpeaker == nil ? "No inferred speaker" : "Speaker off stage")
                }
                Text(
                    replay == nil
                        ? "Speakers aim at the camera. Listeners turn toward the speaker."
                        : "Speaker sets the comparison target. Recorded bytes stay fixed. Reactions can lag or skip a turn."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            Section("Camera at (0, 0, 0)") {
                LabeledContent(
                    "Move flock back", value: String(format: "%.2f m", min(setback, maximumSetback))
                )
                if maximumSetback > 0 {
                    Slider(value: $setback, in: 0...maximumSetback)
                        .accessibilityLabel("Move flock back in metres")
                }
                Button("Reset distance") { setback = 0 }.disabled(setback == 0)
                Text(
                    "The camera is also your listening position. It faces −Z while you orbit. Changes here stay local."
                )
                .font(.caption).foregroundStyle(.secondary)
            }

            if let head = cast.first(where: \.isSelected) {
                Section("Inspect") {
                    Picker("Head", selection: $selected) {
                        ForEach(cast) { head in Text(head.name).tag(head.id) }
                    }
                    let p = head.placement
                    if replay?.metadata.multitrackAudio == true {
                        if let voice = mix.stage.placement(for: p.id) {
                            let gain = voice.isMuted ? "Muted" : voice.gain.formatted(.percent)
                            LabeledContent(
                                "Voice channel", value: "\(voice.audioChannel) · \(gain)")
                        } else {
                            Text("No unique voice channel for this head.").foregroundStyle(.orange)
                        }
                    }
                    Text(
                        String(
                            format: "X %+.2f   Y %+.2f   Z %+.2f m   %+.0f°", p.x, p.y, p.z, p.yaw)
                    )
                    .font(.caption.monospacedDigit())
                    DisclosureGroup("Move this block") {
                        placementSlider("Left / right", p, \.x)
                        placementSlider("Height", p, \.y)
                        placementSlider("Front / back", p, \.z)
                        placementSlider("Facing", p, \.yaw)
                        Button("Reset block") {
                            trial[p.id] = nil
                            setback = min(setback, maximumSetback)
                        }
                        .disabled(trial[p.id] == nil)
                    }
                    if let target = head.aim.target {
                        LabeledContent(
                            "Target",
                            value: target == .zero
                                ? "Camera · You" : cast.first(where: \.isSpeaker)?.name ?? "—")
                    }
                    if let angle = head.aim.separation {
                        LabeledContent("Angle to target", value: String(format: "%.1f°", angle))
                    }
                    if head.creature == nil {
                        Text("Creature configuration unavailable.").foregroundStyle(.orange)
                    } else if head.missingFrame {
                        Text("No creature track at this frame.").foregroundStyle(.orange)
                    }
                    if let mouth = head.aim.mouth, let slot = head.creature?.resolvedMouthSlot {
                        LabeledContent("Mouth · slot \(slot)", value: "\(mouth)")
                    }
                }
                StageJointInspector(
                    head: head, override: $overrides[head.id], preview: animationID == nil)
            }
        }
        .formStyle(.grouped)
    }
}
