import Foundation
import GameController
import Testing

@testable import Creature_Console

@MainActor
@Suite("Gamepad playback cue")
struct GamepadPlaybackCueTests {
    @Test("The system gamepad supplies the symbol and detects a quick Square tap")
    func gameControllerInput() async throws {
        let joystick = SixAxisJoystick()
        let controller = GCController.withExtendedGamepad()
        let pad = try #require(controller.extendedGamepad)
        pad.buttonX.sfSymbolsName = "square.circle"
        joystick.controller = controller
        let cue = joystick.playbackCue
        #expect(cue.buttonSymbol == "square.circle")
        var plays = 0
        cue.arm(owner: UUID(), title: "Outro") { plays += 1 }
        pad.buttonA.setValue(1)
        await drainEvents(on: controller)
        #expect(plays == 0)
        pad.buttonX.setValue(1)
        pad.buttonX.setValue(0)
        await drainEvents(on: controller)
        #expect(plays == 1)
        #expect(!cue.isPressed)
        joystick.controller = nil
        #expect(cue.buttonSymbol == nil)
    }

    private func drainEvents(on controller: GCController) async {
        await withCheckedContinuation { continuation in
            controller.handlerQueue.async { continuation.resume() }
        }
    }

    @Test("A held button must be released, and the next tap plays exactly once")
    func freshPress() {
        let cue = GamepadPlaybackCue()
        cue.setController(symbol: "square.circle", isPressed: true)
        var plays = 0
        cue.arm(owner: UUID(), title: "Outro") {
            #expect(cue.pending == nil)
            plays += 1
        }
        cue.buttonChanged(isPressed: true)
        cue.buttonChanged(isPressed: false)
        #expect(plays == 0)
        cue.buttonChanged(isPressed: true)
        cue.buttonChanged(isPressed: true)
        cue.buttonChanged(isPressed: false)
        cue.buttonChanged(isPressed: true)
        #expect(plays == 1)
    }

    @Test("A reconnect updates the glyph without triggering the cue")
    func reconnect() {
        let cue = GamepadPlaybackCue()
        var played = false
        cue.arm(owner: UUID(), title: "Outro") { played = true }
        cue.setController(symbol: "square.circle", isPressed: false)
        cue.setController(symbol: nil, isPressed: false)
        cue.buttonChanged(isPressed: true)
        #expect(cue.buttonSymbol == nil)
        cue.setController(symbol: "x.circle", isPressed: true)
        #expect(cue.buttonSymbol == "x.circle")
        #expect(!played)
        cue.buttonChanged(isPressed: false)
        cue.buttonChanged(isPressed: true)
        #expect(played)
    }

    @Test("Only the owning screen can cancel a cue, and a cancelled cue never plays")
    func cancellation() {
        let cue = GamepadPlaybackCue()
        let owner = UUID()
        let other = UUID()
        cue.setController(symbol: "x.circle", isPressed: false)
        cue.arm(owner: owner, title: "Outro") { Issue.record("Cancelled cue fired") }
        cue.arm(owner: other, title: "Intro") { Issue.record("Second cue fired") }
        cue.cancel(owner: other)
        #expect(cue.pending?.title == "Outro")
        cue.cancel(owner: owner)
        #expect(cue.pending == nil)
        cue.buttonChanged(isPressed: true)
    }
}
