import Foundation

/// A target in stage coordinates and the joint readings for one head. The target is a
/// comparison, never an instruction to move hardware or a reconstruction of the server RNG.
public struct StageAim: Sendable {
    /// Speakers play to the listener at the origin, regardless of where the previous speaker
    /// stood. During silence we have no target to compare with the recorded motion.
    public static func target(for placement: StagePlacement, speaker: StagePlacement?) -> SIMD3<
        Float
    >? {
        guard let speaker else { return nil }
        return speaker.id == placement.id ? .zero : speaker.position
    }

    public struct Joint: Sendable {
        public let axis: GazeAxis
        public let slot: Int?
        public let requested: Float?
        public let referenceByte: UInt8?
        public let byte: UInt8?
        public let degrees: Float?

        public var outsideTravel: Bool {
            guard let requested, axis.isValid else { return false }
            return requested < min(axis.degreesAtMin, axis.degreesAtMax)
                || requested > max(axis.degreesAtMin, axis.degreesAtMax)
        }

        init(axis: GazeAxis, inputs: [Input], requested: Float?, frame: Data?, preview: Bool) {
            self.axis = axis
            self.requested = requested
            let slot = inputs.first { $0.name == axis.input }.map { Int($0.slot) }
            self.slot = slot
            let sweep = axis.degreesAtMax - axis.degreesAtMin
            let centre = (axis.degreesAtMax + axis.degreesAtMin) / 2
            let range = abs(sweep) / 2
            // GazeTrack.cpp softClip + angleToByte. Reversed endpoints are intentional.
            var reference: UInt8?
            if let requested, axis.isValid, centre.isFinite, range.isFinite, range > 0 {
                let clipped = centre + range * tanh((requested - centre) / range)
                let scaled = (clipped - axis.degreesAtMin) / sweep * 255
                if scaled.isFinite { reference = UInt8(min(255, max(0, scaled.rounded()))) }
            }
            referenceByte = reference
            let sample = slot.flatMap { preview ? reference : frame?.sample(at: $0) }
            byte = sample
            if let sample, axis.isValid, sweep.isFinite {
                degrees = axis.degreesAtMin + Float(sample) / 255 * sweep
            } else {
                degrees = nil
            }
        }
    }

    public let pan: Joint?
    public let elevation: Joint?
    public let cock: Joint?
    public let direction: SIMD3<Float>
    public let target: SIMD3<Float>?
    public let separation: Float?
    public let mouth: UInt8?

    /// In preview mode only, drive the configured axes with the static, clipped target.
    /// A missing replay frame must never be replaced by an apparently perfect aim.
    public init(
        placement: StagePlacement, creature: Creature?, target: SIMD3<Float>?,
        frame: Data?, preview: Bool, configuration: GazeConfig? = nil
    ) {
        let delta = target.map { $0 - placement.position }
        let relative = delta.map {
            StagePlacement.normalizedYaw(StageFrame.bearing(dx: $0.x, dz: $0.z) - placement.yaw)
        }
        let pitch = delta.map { atan2($0.y, hypot($0.x, $0.z)) * 180 / Float.pi }
        let gaze = configuration ?? creature?.gaze
        func joint(_ axis: GazeAxis?, _ requested: Float?) -> Joint? {
            axis.map {
                Joint(
                    axis: $0, inputs: creature?.inputs ?? [], requested: requested,
                    frame: frame, preview: preview)
            }
        }
        pan = joint(gaze?.pan, relative)
        elevation = joint(gaze?.elevation, pitch)
        // Cock rolls around the sight line. It has no geometric target.
        cock = joint(gaze?.cock, nil)
        mouth = creature.flatMap { frame?.sample(at: $0.resolvedMouthSlot) }
        self.target = target
        let forward = Self.forward(
            yaw: placement.yaw + (pan?.degrees ?? 0),
            elevation: elevation?.degrees ?? 0)
        direction = forward
        if let delta, pan?.degrees != nil, elevation?.degrees != nil {
            let distance = hypot(hypot(delta.x, delta.z), delta.y)
            let dot = (forward * delta).sum()
            separation = distance > 0 ? acos(min(1, max(-1, dot / distance))) * 180 / .pi : nil
        } else {
            separation = nil
        }
    }

    public static func forward(yaw: Float, elevation: Float) -> SIMD3<Float> {
        let heading = yaw * (.pi / 180)
        let pitch = elevation * (.pi / 180)
        return SIMD3(-sin(heading) * cos(pitch), sin(pitch), cos(heading) * cos(pitch))
    }
}

extension StagePlacement {
    public var position: SIMD3<Float> { SIMD3(x, y, z) }
}

extension Data {
    fileprivate func sample(at slot: Int) -> UInt8? {
        guard slot >= 0, slot < count else { return nil }
        return self[startIndex + slot]
    }
}

/// Index the original frames once. Fixture tracks do not drive creatures. Speaker spans are
/// estimates because the finished mouth slot can also contain motion from an idle loop.
public struct StageReplay: Sendable {
    public struct Turn: Sendable {
        public let creatureID: CreatureIdentifier
        public let frames: Range<Int>
    }

    public let metadata: AnimationMetadata
    public let frameCount: Int
    public let turns: [Turn]
    private let tracks: [CreatureIdentifier: [Data]]

    public init(animation: Animation, creatures: [Creature]) {
        metadata = animation.metadata
        var index: [CreatureIdentifier: [Data]] = [:]
        var spans: [Turn] = []
        let tolerance = max(1, 400 / max(1, Int(animation.metadata.millisecondsPerFrame)))
        for track in animation.tracks {
            guard let id = track.creatureId?.lowercased(), index[id] == nil else { continue }
            index[id] = track.frames
            guard let creature = creatures.first(where: { $0.id.lowercased() == id }) else {
                continue
            }
            let slot = creature.resolvedMouthSlot
            // JobWorker.cpp and buildSpeakerTimeline merge short pauses between words.
            var start: Int?
            var last = 0
            for (i, data) in track.frames.enumerated() {
                if let value = data.sample(at: slot), value > 0 {
                    if start == nil { start = i }
                    last = i
                } else if let first = start, i - last > tolerance {
                    spans.append(Turn(creatureID: id, frames: first..<(last + 1)))
                    start = nil
                }
            }
            if let start { spans.append(Turn(creatureID: id, frames: start..<(last + 1))) }
        }
        tracks = index
        frameCount = index.values.map(\.count).max() ?? 0
        turns = spans.sorted { $0.frames.lowerBound < $1.frames.lowerBound }
    }

    public func frame(for id: CreatureIdentifier, at index: Int) -> Data? {
        guard let frames = tracks[id.lowercased()], frames.indices.contains(index) else {
            return nil
        }
        return frames[index]
    }

    public func speaker(at frame: Int) -> CreatureIdentifier? {
        turns.last { $0.frames.contains(frame) }?.creatureID
    }
}
