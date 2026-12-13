import Foundation
import Testing

@testable import CreatureAppSupport

// `#expect` can't evaluate a `mutating` call, so each claim is bound to a local first.
@Suite("JoystickIdleDetector")
struct JoystickIdleDetectorTests {

    /// Every test runs on a fixed origin and moves time forward explicitly.
    let start = ContinuousClock.now

    let resting: [UInt8] = [127, 127, 127, 127, 0, 0]
    let noButtons = [false, false, false, false]
    let tenMinutes = Duration.seconds(600)

    func at(_ seconds: Double) -> ContinuousClock.Instant {
        start.advanced(by: .milliseconds(Int(seconds * 1000)))
    }

    func detector() -> JoystickIdleDetector {
        JoystickIdleDetector(axisDeadband: 8, warningLead: .seconds(30), now: start)
    }

    // MARK: - Deadband

    @Test("the first sample sets the anchor and is not activity")
    func firstSampleIsNotActivity() {
        var idle = detector()
        let input = idle.observe(axes: resting, buttons: noButtons, at: at(5))
        #expect(input == nil)
        #expect(idle.lastActivity == start)
    }

    @Test("noise inside the deadband is not activity")
    func noiseInsideDeadbandIsIdle() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        for (step, wiggle) in [3, -5, 8, -8, 0, 6].enumerated() {
            var axes = resting
            axes[0] = UInt8(127 + wiggle)
            axes[3] = UInt8(127 - wiggle)
            let input = idle.observe(axes: axes, buttons: noButtons, at: at(Double(step + 1)))
            #expect(input == nil)
        }
        #expect(idle.lastActivity == start)
    }

    @Test("moving an axis past the deadband is activity, and says which axis and how far")
    func movePastDeadbandIsActivity() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        var axes = resting
        axes[1] = 127 + 9
        let input = idle.observe(axes: axes, buttons: noButtons, at: at(60))
        #expect(input == .axis(index: 1, delta: 9))
        #expect(idle.lastActivity == at(60))
    }

    @Test("a move in the downward direction counts too, without overflow at 0")
    func moveDownwardIsActivity() {
        var idle = detector()
        var axes = resting
        axes[4] = 200
        idle.observe(axes: axes, buttons: noButtons, at: at(0))
        axes[4] = 0
        let input = idle.observe(axes: axes, buttons: noButtons, at: at(1))
        #expect(input == .axis(index: 4, delta: 200))
    }

    @Test("slow drift is measured against the anchor, not the previous frame")
    func slowDriftAccumulatesAgainstAnchor() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))

        // One step per sample never exceeds the deadband frame-to-frame...
        var axes = resting
        var activeAt: Int?
        for step in 1...20 {
            axes[0] = UInt8(127 + step)
            if idle.observe(axes: axes, buttons: noButtons, at: at(Double(step))) != nil {
                activeAt = step
                break
            }
        }
        // ...but the ninth step is 9 away from where it started.
        #expect(activeAt == 9)
    }

    @Test("after activity the anchor moves, so holding the new position is idle")
    func holdingStillAfterMoveIsIdle() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        var axes = resting
        axes[0] = 255
        idle.observe(axes: axes, buttons: noButtons, at: at(1))
        let stillActive = idle.observe(axes: axes, buttons: noButtons, at: at(2))
        #expect(stillActive == nil)
        #expect(idle.lastActivity == at(1))
    }

    @Test("a joystick coming or going re-anchors without counting as activity")
    func axisCountChangeOnlyReanchors() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        let eightAxes = [UInt8](repeating: 30, count: 8)
        let switched = idle.observe(axes: eightAxes, buttons: noButtons, at: at(3))
        #expect(switched == nil)
        #expect(idle.lastActivity == start)

        // ...and the new joystick's resting position is the new anchor.
        let thenStill = idle.observe(axes: eightAxes, buttons: noButtons, at: at(4))
        #expect(thenStill == nil)
        var moved = eightAxes
        moved[7] = 90
        let thenMoved = idle.observe(axes: moved, buttons: noButtons, at: at(5))
        #expect(thenMoved == .axis(index: 7, delta: 60))
    }

    @Test("a flapping joystick can't keep the stream alive")
    func flappingJoystickStillGoesIdle() {
        var idle = detector()
        let eightAxes = [UInt8](repeating: 127, count: 8)
        for second in 0..<600 {
            let axes = second.isMultiple(of: 2) ? resting : eightAxes
            idle.observe(axes: axes, buttons: noButtons, at: at(Double(second)))
        }
        #expect(idle.idleDuration(at: at(600)) == tenMinutes)
    }

    // MARK: - Buttons

    @Test("pressing a button is activity")
    func buttonPressIsActivity() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        let input = idle.observe(
            axes: resting, buttons: [false, true, false, false], at: at(120))
        #expect(input == .button(index: 1))
        #expect(idle.lastActivity == at(120))
    }

    @Test("holding a button down is not activity after the press")
    func heldButtonIsNotActivity() {
        var idle = detector()
        let held = [true, false, false, false]
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        idle.observe(axes: resting, buttons: held, at: at(1))
        let stillHeld = idle.observe(axes: resting, buttons: held, at: at(2))
        let released = idle.observe(axes: resting, buttons: noButtons, at: at(3))
        #expect(stillHeld == nil)
        #expect(released == nil)
        #expect(idle.lastActivity == at(1))
    }

    @Test("a button already held when the stream starts is not a press")
    func buttonHeldAtStartIsNotActivity() {
        var idle = detector()
        let input = idle.observe(
            axes: resting, buttons: [false, false, true, false], at: at(1))
        #expect(input == nil)
    }

    // MARK: - Warning, then stop

    @Test("idle duration counts from the last activity")
    func idleDurationCountsFromLastActivity() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        #expect(idle.idleDuration(at: at(90)) == .seconds(90))
        idle.observe(axes: resting, buttons: [true, false, false, false], at: at(100))
        #expect(idle.idleDuration(at: at(130)) == .seconds(30))
    }

    @Test("nothing happens before the warning is due")
    func nothingBeforeWarning() {
        var idle = detector()
        let action = idle.evaluate(at: at(569), timeout: tenMinutes)
        #expect(action == .none)
        #expect(idle.isWarning == false)
    }

    @Test("warns once, thirty seconds before the timeout")
    func warnsOnce() {
        var idle = detector()
        let first = idle.evaluate(at: at(570), timeout: tenMinutes)
        #expect(first == .warn(remaining: .seconds(30)))
        #expect(idle.isWarning)
        #expect(idle.stopDeadline == at(600))
        let second = idle.evaluate(at: at(580), timeout: tenMinutes)
        #expect(second == .none)
    }

    @Test("stops when the warning runs out")
    func stopsAtTimeout() {
        var idle = detector()
        _ = idle.evaluate(at: at(570), timeout: tenMinutes)
        let early = idle.evaluate(at: at(599.98), timeout: tenMinutes)
        #expect(early == .none)
        let action = idle.evaluate(at: at(600), timeout: tenMinutes)
        #expect(action == .stop(idleFor: tenMinutes))
    }

    @Test("a stop that is overdue is still warned first, for the full lead")
    func overdueStopIsWarnedFirst() {
        // The setting was lowered (or the app was suspended) past the timeout.
        var idle = detector()
        let first = idle.evaluate(at: at(360), timeout: .seconds(300))
        #expect(first == .warn(remaining: .seconds(30)))
        let tooSoon = idle.evaluate(at: at(389), timeout: .seconds(300))
        #expect(tooSoon == .none)
        let stop = idle.evaluate(at: at(390), timeout: .seconds(300))
        #expect(stop == .stop(idleFor: .seconds(390)))
    }

    @Test("a timeout shorter than the lead still gets the full warning")
    func shortTimeoutGetsFullWarning() {
        var idle = detector()
        let warning = idle.evaluate(at: at(1), timeout: .seconds(20))
        #expect(warning == .warn(remaining: .seconds(30)))
        let notYet = idle.evaluate(at: at(20), timeout: .seconds(20))
        #expect(notYet == .none)
        let stop = idle.evaluate(at: at(31), timeout: .seconds(20))
        #expect(stop == .stop(idleFor: .seconds(31)))
    }

    @Test("activity during the warning withdraws it and restarts the clock")
    func activityWithdrawsWarning() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        let firstWarning = idle.evaluate(at: at(575), timeout: tenMinutes)
        #expect(firstWarning == .warn(remaining: .seconds(30)))

        // Someone nudges the stick in the warning window.
        var axes = resting
        axes[2] = 60
        idle.observe(axes: axes, buttons: noButtons, at: at(590))
        #expect(idle.isWarning == false)

        let afterNudge = idle.evaluate(at: at(1000), timeout: tenMinutes)
        #expect(afterNudge == .none)
        let secondWarning = idle.evaluate(at: at(1160), timeout: tenMinutes)
        #expect(secondWarning == .warn(remaining: .seconds(30)))
        let stop = idle.evaluate(at: at(1190), timeout: tenMinutes)
        #expect(stop == .stop(idleFor: tenMinutes))
    }

    @Test("a button press during the warning withdraws it")
    func buttonWithdrawsWarning() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        _ = idle.evaluate(at: at(580), timeout: tenMinutes)
        idle.observe(axes: resting, buttons: [false, false, false, true], at: at(581))
        #expect(idle.isWarning == false)
        let action = idle.evaluate(at: at(600), timeout: tenMinutes)
        #expect(action == .none)
    }

    @Test("raising the timeout during the warning withdraws it")
    func longerTimeoutWithdrawsWarning() {
        var idle = detector()
        _ = idle.evaluate(at: at(580), timeout: tenMinutes)
        let raised = idle.evaluate(at: at(581), timeout: .seconds(1800))
        #expect(raised == .none)
        #expect(idle.isWarning == false)
        let atOldDeadline = idle.evaluate(at: at(600), timeout: .seconds(1800))
        #expect(atOldDeadline == .none)
    }

    @Test("turning auto-stop off during the warning withdraws it")
    func turningOffWithdrawsWarning() {
        var idle = detector()
        _ = idle.evaluate(at: at(580), timeout: tenMinutes)
        let off = idle.evaluate(at: at(590), timeout: nil)
        #expect(off == .none)
        #expect(idle.isWarning == false)
    }

    @Test("reset restarts the clock, withdraws the warning and forgets the anchor")
    func resetRestartsEverything() {
        var idle = detector()
        idle.observe(axes: resting, buttons: noButtons, at: at(0))
        _ = idle.evaluate(at: at(580), timeout: tenMinutes)

        idle.reset(at: at(700))
        #expect(idle.lastActivity == at(700))
        #expect(idle.isWarning == false)

        // A different resting position after reset is the new anchor, not a move.
        var axes = resting
        axes[0] = 30
        let firstAfterReset = idle.observe(axes: axes, buttons: noButtons, at: at(701))
        #expect(firstAfterReset == nil)

        let warning = idle.evaluate(at: at(1270), timeout: tenMinutes)
        #expect(warning == .warn(remaining: .seconds(30)))
    }

    // MARK: - Disabled

    @Test("with auto-stop off, an idle stream is never warned or stopped")
    func disabledNeverActs() {
        var idle = detector()
        for hours: Double in [0, 1, 24, 720] {
            let action = idle.evaluate(at: at(hours * 3600), timeout: nil)
            #expect(action == .none)
        }
    }

    @Test("the default warning lead is the setting's")
    func defaultLeadIsTheSettings() {
        let idle = JoystickIdleDetector(now: start)
        #expect(idle.warningLead == StreamingIdleStop.warningLead)
        #expect(idle.axisDeadband == 8)
    }
}

@Suite("StreamingIdleStop setting")
struct StreamingIdleStopTests {

    @Test("the default is ten minutes")
    func defaultIsTenMinutes() {
        #expect(StreamingIdleStop.defaultMinutes == 10)
        #expect(
            StreamingIdleStop.timeout(minutes: StreamingIdleStop.defaultMinutes) == .seconds(600))
    }

    @Test("zero turns auto-stop off")
    func zeroIsOff() {
        #expect(StreamingIdleStop.timeout(minutes: 0) == nil)
        #expect(StreamingIdleStop.label(minutes: 0) == "Off")
    }

    @Test("minutes convert to a Duration")
    func minutesConvert() {
        #expect(StreamingIdleStop.timeout(minutes: 1) == .seconds(60))
        #expect(StreamingIdleStop.timeout(minutes: 60) == .seconds(3600))
    }

    @Test("an enormous value is clamped instead of overflowing")
    func enormousValueIsClamped() {
        let day = Duration.seconds(StreamingIdleStop.maximumMinutes * 60)
        #expect(StreamingIdleStop.timeout(minutes: Int.max) == day)
        #expect(StreamingIdleStop.timeout(minutes: Int.min) == nil)
    }

    @Test("labels read naturally")
    func labels() {
        #expect(StreamingIdleStop.label(minutes: 1) == "1 minute")
        #expect(StreamingIdleStop.label(minutes: 15) == "15 minutes")
    }

    @Test("the choices include off and the default, in order, within the maximum")
    func choices() {
        #expect(StreamingIdleStop.choices.contains(0))
        #expect(StreamingIdleStop.choices.contains(StreamingIdleStop.defaultMinutes))
        #expect(StreamingIdleStop.choices == StreamingIdleStop.choices.sorted())
        #expect(StreamingIdleStop.choices.allSatisfy { $0 <= StreamingIdleStop.maximumMinutes })
    }

    @Test("the stored setting: missing, valid, and damaged values")
    func storedSetting() throws {
        let suite = "JoystickIdleDetectorTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = StreamingIdleStop.minutesKey

        // Missing reads as the default, not as Off.
        #expect(StreamingIdleStop.storedMinutes(in: defaults) == 10)

        defaults.set(0, forKey: key)
        #expect(StreamingIdleStop.storedMinutes(in: defaults) == 0)
        defaults.set(30, forKey: key)
        #expect(StreamingIdleStop.storedMinutes(in: defaults) == 30)
        defaults.set(3, forKey: key)  // Not a picker choice, but sane: honoured.
        #expect(StreamingIdleStop.storedMinutes(in: defaults) == 3)

        // Damaged values fall back to the default rather than crashing or switching off.
        for damaged in [Int.max, Int.min, -1, StreamingIdleStop.maximumMinutes + 1] {
            defaults.set(damaged, forKey: key)
            #expect(StreamingIdleStop.storedMinutes(in: defaults) == 10)
        }
        defaults.set("ten", forKey: key)
        #expect(StreamingIdleStop.storedMinutes(in: defaults) == 10)
    }
}
