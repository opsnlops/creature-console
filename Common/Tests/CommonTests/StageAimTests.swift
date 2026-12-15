import Foundation
import Testing

@testable import Common

@Suite("Stage aim")
struct StageAimTests {
    private func bird(slot: UInt16 = 0, inverted: Bool = false) -> Creature {
        Creature(
            id: "mango", name: "Mango", channelOffset: 121, mouthSlot: 7, audioChannel: 2,
            inputs: [
                Input(name: "beak", slot: 4, width: 1, joystickAxis: 0),
                Input(name: "neck", slot: slot, width: 1, joystickAxis: 0),
                Input(name: "tilt", slot: 2, width: 1, joystickAxis: 0),
                Input(name: "height", slot: 3, width: 1, joystickAxis: 0),
            ], mouthInput: "beak",
            gaze: GazeConfig(
                pan: GazeAxis(
                    input: "neck", degreesAtMin: inverted ? 55 : -55,
                    degreesAtMax: inverted ? -55 : 55),
                elevation: GazeAxis(input: "height", degreesAtMin: -25, degreesAtMax: 25),
                cock: GazeAxis(input: "tilt", degreesAtMin: -20, degreesAtMax: 20)))
    }

    @Test("A speaker plays to the camera and listeners aim at the speaker")
    func cameraTarget() {
        let mango = StagePlacement(creatureID: "mango", x: 0.72, z: 0.06)
        let kenny = StagePlacement(creatureID: "kenny", x: -0.48, z: 0.06)
        #expect(StageAim.target(for: mango, speaker: mango) == .zero)
        #expect(StageAim.target(for: mango, speaker: kenny) == kenny.position)
        #expect(StageAim.target(for: kenny, speaker: mango) == mango.position)
        #expect(StageAim.target(for: mango, speaker: nil) == nil)
    }

    @Test("Workbench puts the camera beyond Mango's pan travel")
    func workbench() throws {
        var placement = StagePlacement(creatureID: "mango", x: 0.7151872, z: 0.06512165)
        let aim = StageAim(
            placement: placement, creature: bird(), target: .zero, frame: nil, preview: true)
        let angle = try #require(aim.pan?.requested)
        #expect(abs(angle - 95.203) < 0.01)
        #expect(aim.pan?.byte == 247)
        #expect(aim.pan?.outsideTravel == true)
        #expect(aim.direction.x < 0)
        #expect(aim.direction.z > 0)
        #expect(try #require(aim.separation) > 43)
        placement.z -= 2
        let moved = StageAim(
            placement: placement, creature: bird(), target: .zero, frame: nil, preview: true)
        #expect(try #require(moved.separation) < 2)
        #expect(moved.pan?.outsideTravel == false)
        #expect(moved.pan?.byte == 173)
    }

    @Test("Server Layout B signed angles and Face Me agree with the map")
    func signedAngles() throws {
        var a = StagePlacement(creatureID: "mango", x: -2.4, y: 0.1, z: -3, yaw: -35)
        let aim = StageAim(
            placement: a, creature: bird(), target: SIMD3(-0.8, -0.3, -3.4), frame: nil,
            preview: true)
        #expect(abs(try #require(aim.pan?.requested) + 69) < 0.5)
        #expect(abs(try #require(aim.elevation?.requested) + 13.6) < 0.3)
        a.yaw = StageFrame.headingTowardListener(from: (a.x, a.y, a.z))
        let facing = StageAim(
            placement: a, creature: bird(), target: .zero, frame: nil, preview: true)
        #expect(abs(try #require(facing.pan?.requested)) < 0.001)
        #expect(facing.direction.x > 0)
        #expect(facing.direction.y < 0)
    }

    @Test("Named slots, reversed calibration and roll independent of heading")
    func samples() {
        let p = StagePlacement(creatureID: "mango", x: 1, z: -1)
        let bytes = Data([0, 0, 255, 255, 11, 255])
        for (slot, inverted) in [(UInt16(0), false), (5, true)] {
            let aim = StageAim(
                placement: p, creature: bird(slot: slot, inverted: inverted),
                target: .zero, frame: bytes, preview: false)
            #expect(aim.pan?.degrees == -55)
            #expect(aim.cock?.degrees == 20)
            #expect(aim.elevation?.degrees == 25)
            #expect(aim.mouth == 11)
            #expect(aim.direction.x > 0)
        }
    }

    @Test("Missing samples and unknown inputs never fabricate a recorded direction")
    func missing() {
        let p = StagePlacement(creatureID: "mango", x: 0, z: -1)
        for frame in [nil, Data(), Data([0])] {
            let aim = StageAim(
                placement: p, creature: bird(slot: 5), target: .zero, frame: frame, preview: false)
            #expect(aim.pan?.degrees == nil)
            #expect(aim.separation == nil)
        }
        let unknown = GazeConfig(pan: GazeAxis(input: "other", degreesAtMin: -30, degreesAtMax: 30))
        let aim = StageAim(
            placement: p, creature: bird(), target: .zero, frame: Data([1]), preview: true,
            configuration: unknown)
        #expect(aim.pan?.slot == nil)
        #expect(aim.pan?.byte == nil)
    }

    @Test("Merge mouth pauses, ignore fixtures and respect short tracks")
    func replay() {
        var animation = Animation()
        animation.metadata.millisecondsPerFrame = 100
        let frames = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1].map { Data([0, 0, 0, 0, UInt8($0)]) }
        animation.tracks = [
            Track(id: UUID(), creatureId: "MANGO", animationId: animation.id, frames: frames),
            Track(id: UUID(), creatureId: "short", animationId: animation.id, frames: [Data([1])]),
            Track(
                id: UUID(), fixtureId: "lights", animationId: animation.id, frames: frames + frames),
        ]
        let replay = StageReplay(animation: animation, creatures: [bird()])
        #expect(replay.frameCount == 12)
        #expect(replay.turns.map(\.frames) == [0..<6, 11..<12])
        #expect(replay.speaker(at: 4) == "mango")
        #expect(replay.speaker(at: 6) == nil)
        #expect(replay.frame(for: "short", at: 1) == nil)
        #expect(replay.frame(for: "mango", at: 0) == frames.first)
    }
}
