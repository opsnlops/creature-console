import Common
import CoreHaptics
import Foundation
import GameController
import OSLog
import SwiftUI

/// One axis of a gamepad. Confined to the main actor along with the joystick that owns it.
@MainActor
final class Axis: @MainActor CustomStringConvertible {
    var axisType: AxisType
    var name: String = ""
    var value: UInt8

    var rawValue: Float = 0 {
        didSet {

            var mappedvalue = Float(0.0)

            switch axisType {
            case (.gamepad):
                // The raw value is a value of -1.0 to 1.0, where the center is 0. Let's map this to a value that we normally use on our creature joysticks
                mappedvalue = Float(UInt8.max) * Float((rawValue + 1.0) / 2)

            default:
                mappedvalue = Float(UInt8.max) * Float(rawValue)
            }

            value = UInt8(round(mappedvalue))
        }
    }

    nonisolated init(axisType: AxisType = .gamepad, value: UInt8 = 127) {
        self.axisType = axisType
        self.value = value
    }

    var description: String {
        return String(value)
    }

    enum AxisType: CustomStringConvertible {
        case gamepad
        case trigger

        var description: String {
            switch self {
            case .gamepad:
                return "Gamepad"
            case .trigger:
                return "Trigger"
            }
        }
    }
}


/// The system (GameController) joystick. Main-actor isolated: GameController posts its
/// notifications on the main queue, and the controller's light and haptics engines are
/// main-thread-affine.
@MainActor
final class SixAxisJoystick: Joystick {

    var axises: [Axis]
    var aButtonPressed = false
    var bButtonPressed = false
    var xButtonPressed = false
    var yButtonPressed = false

    /// Event-driven state mirror: GameController pushes value changes to us (via
    /// `valueChangedHandler`), and every change is published here so the event loop can
    /// sample without a main-actor hop (issue #56).
    nonisolated let mirror = JoystickStateMirror(
        initial: JoystickState(
            connected: false,
            // Axes 4 and 5 are triggers, which rest at 0 rather than center.
            values: [127, 127, 127, 127, 0, 0],
            aButtonPressed: false, bButtonPressed: false,
            xButtonPressed: false, yButtonPressed: false,
            serialNumber: nil, versionNumber: nil, manufacturer: nil))

    // The ACW joystick has no face buttons. Keep the system gamepad available for cues
    // even when the ACW joystick is selected for motion.
    lazy var playbackCue = GamepadPlaybackCue()

    var controller: GCController? {
        didSet {
            guard controller !== oldValue else { return }
            oldValue?.extendedGamepad?.valueChangedHandler = nil
            oldValue?.extendedGamepad?.buttonX.pressedChangedHandler = nil
            registerValueChangedHandler()
            // A haptics engine belongs to the controller that made it.
            releaseHapticsEngine()
        }
    }
    let logger = Logger(subsystem: "io.opsnlops.CreatureConsole", category: "SixAxisJoystick")

    // Retain a controller haptics engine for countdown and warning pulses so it isn't
    // deallocated between calls
    private var hapticsEngine: CHHapticEngine?

    /// Task used to coordinate and cancel any in-flight countdown sequence.
    private var recordingCountdownTask: Task<Void, Never>? = nil

    #if os(iOS)
        var virtualJoysick = VirtualJoystick()
        var virtualJoystickConnected = false
    #endif

    var manufacturer: String {
        controller?.vendorName ?? "🎮"
    }

    var versionNumber: Int {
        return -1
    }

    var serialNumber: String {
        return "Unknown S/N"
    }

    nonisolated init() {
        // Axes 4 and 5 are triggers
        self.axises = [
            Axis(), Axis(), Axis(), Axis(),
            Axis(axisType: .trigger, value: 0),
            Axis(axisType: .trigger, value: 0),
        ]

        // Pay attention to the joystick, even when in the background
        GCController.shouldMonitorBackgroundEvents = true
    }

    func getValues() -> [UInt8] {
        return axises.map { $0.value }
    }

    func isConnected() -> Bool {
        return controller != nil
    }


    func getAButtonSymbol() -> String {
        return controller?.extendedGamepad?.buttonA.sfSymbolsName ?? "a.circle"
    }
    func getBButtonSymbol() -> String {
        return controller?.extendedGamepad?.buttonB.sfSymbolsName ?? "b.circle"
    }
    func getXButtonSymbol() -> String {
        return controller?.extendedGamepad?.buttonX.sfSymbolsName ?? "x.circle"
    }
    func getYButtonSymbol() -> String {
        return controller?.extendedGamepad?.buttonY.sfSymbolsName ?? "y.circle"
    }


    func updateJoystickLight(activity: Activity) {
        // Update the light when this changes
        guard let controller = self.controller else {
            logger.debug("No controller available for joystick light update")
            return
        }
        let color = activity.controllerLightColor
        logger.debug(
            "SixAxisJoystick: Setting joystick light to RGB(\(color.red),\(color.green),\(color.blue)) for activity: \(activity.description)"
        )
        controller.light?.color = color
    }

    func showVirtualJoystickIfNeeded() {

        #if os(iOS)
            if GCController.controllers().isEmpty {
                logger.info("creating virtual joystick")
                virtualJoysick.create()
                virtualJoysick.connect()
                virtualJoystickConnected = true
            }
        #endif

    }

    func removeVirtualJoystickIfNeeded() {
        #if os(iOS)
            if virtualJoystickConnected {
                virtualJoysick.disconnect()
                virtualJoystickConnected = false
                logger.info("disconnecting virtual joystick")
            }
        #endif
    }


    /// Ask the OS to push value changes to us. GameController calls the handler on its
    /// `handlerQueue` (the main queue by default), so `assumeIsolated` asserts an existing
    /// fact — same pattern as the IOKit callbacks on the ACW joystick.
    private func registerValueChangedHandler() {
        guard let gamepad = controller?.extendedGamepad else {
            // Controller went away (or isn't an extended gamepad) — publish disconnected.
            playbackCue.setController(symbol: nil, isPressed: false)
            mirror.update(currentState())
            logger.info("no extended gamepad connected; joystick mirror marked disconnected")
            return
        }

        // Use the event's pressed value. Re-reading the pad can miss a quick tap if
        // the button has already been released by the time the main queue handles it.
        playbackCue.setController(symbol: getXButtonSymbol(), isPressed: gamepad.buttonX.isPressed)
        gamepad.buttonX.pressedChangedHandler = { [weak self] button, _, pressed in
            let source = ObjectIdentifier(button)
            MainActor.assumeIsolated {
                guard let self, let current = self.controller?.extendedGamepad?.buttonX,
                    ObjectIdentifier(current) == source
                else { return }
                self.playbackCue.buttonChanged(isPressed: pressed)
            }
        }

        gamepad.valueChangedHandler = { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refreshFromGamepad()
            }
        }

        // Seed the mirror with the current hardware state right away rather than waiting
        // for the first input event.
        refreshFromGamepad()
    }

    private func refreshFromGamepad() {

        guard let joystick = controller?.extendedGamepad else { return }

        if axises[0].rawValue != joystick.leftThumbstick.xAxis.value {
            axises[0].rawValue = joystick.leftThumbstick.xAxis.value
        }

        if axises[1].rawValue != joystick.leftThumbstick.yAxis.value {
            axises[1].rawValue = joystick.leftThumbstick.yAxis.value
        }

        if axises[2].rawValue != joystick.rightThumbstick.xAxis.value {
            axises[2].rawValue = joystick.rightThumbstick.xAxis.value
        }

        if axises[3].rawValue != joystick.rightThumbstick.yAxis.value {
            axises[3].rawValue = joystick.rightThumbstick.yAxis.value
        }

        if axises[4].rawValue != joystick.leftTrigger.value {
            axises[4].rawValue = joystick.leftTrigger.value
        }

        if axises[5].rawValue != joystick.rightTrigger.value {
            axises[5].rawValue = joystick.rightTrigger.value
        }

        if joystick.buttonA.isPressed != self.aButtonPressed {
            self.aButtonPressed = joystick.buttonA.isPressed
        }

        if joystick.buttonB.isPressed != self.bButtonPressed {
            self.bButtonPressed = joystick.buttonB.isPressed
        }

        if joystick.buttonX.isPressed != self.xButtonPressed {
            self.xButtonPressed = joystick.buttonX.isPressed
        }

        if joystick.buttonY.isPressed != self.yButtonPressed {
            self.yButtonPressed = joystick.buttonY.isPressed
        }

        mirror.update(currentState())
    }

    private func currentState() -> JoystickState {
        JoystickState(
            connected: controller != nil,
            values: getValues(),
            aButtonPressed: aButtonPressed,
            bButtonPressed: bButtonPressed,
            xButtonPressed: xButtonPressed,
            yButtonPressed: yButtonPressed,
            // GameController doesn't expose a serial or firmware version — publish nil
            // rather than placeholder junk for the UI to awkwardly render.
            serialNumber: nil,
            versionNumber: nil,
            manufacturer: controller?.vendorName)
    }

}

extension SixAxisJoystick {
    /// Plays a short countdown rumble sequence at 2.0s, 2.5s, 3.0s and a heavy pulse at 3.5s.
    /// Call this at the same moment you start the countdown audio.
    func playRecordingCountdownHaptics() {
        // Cancel any existing sequence first
        recordingCountdownTask?.cancel()
        recordingCountdownTask = Task {
            await self.playCountdown(times: [
                (seconds: 2.0, intensity: 0.45, sharpness: 0.4, duration: 0.06),
                (seconds: 2.5, intensity: 0.65, sharpness: 0.4, duration: 0.06),
                (seconds: 3.0, intensity: 0.85, sharpness: 0.4, duration: 0.06),
                (seconds: 3.5, intensity: 1.0, sharpness: 0.9, duration: 0.20),
            ])
        }
    }

    /// Cancel any pending countdown pulses (e.g., user backs out).
    func cancelRecordingCountdownHaptics() {
        recordingCountdownTask?.cancel()
        recordingCountdownTask = nil
        releaseHapticsEngine()
    }

    /// Whether a controller is connected that can show the idle-stop warning (#326).
    var canShowIdleStopWarning: Bool {
        controller?.light != nil || controller?.haptics != nil
    }

    /// Warns whoever holds the controller that an idle stream is about to be stopped (#326):
    /// the light bar flashes amber at 2 Hz and the controller buzzes hard and sharp, loudly
    /// enough to hear across the room: every 3 seconds, then every second for the last 10.
    ///
    /// Runs for `duration`, or until the calling task is cancelled. It checks for cancellation
    /// before every write, so once the caller has awaited the cancelled task, nothing touches
    /// the controller again. The caller (`JoystickManager`) restores the light afterwards.
    func runIdleStopWarning(lasting duration: Duration) async {
        defer { releaseHapticsEngine() }

        let clock = ContinuousClock()
        let end = clock.now.advanced(by: duration)
        let step = Duration.milliseconds(250)
        var next = clock.now
        var tick = 0

        while next < end, !Task.isCancelled {
            controller?.light?.color = tick.isMultiple(of: 2) ? .idleStopWarning : .lightOff

            // Every 3 s (12 steps), then every second (4 steps) for the last 10 s.
            let stepsPerBuzz = next.duration(to: end) > .seconds(10) ? 12 : 4
            if tick.isMultiple(of: stepsPerBuzz) {
                playPulse(intensity: 1.0, sharpness: 0.9, duration: 0.35)
            }

            tick += 1
            next = next.advanced(by: step)
            do {
                try await clock.sleep(until: next)
            } catch {
                return
            }
        }
    }

    // MARK: - Private helpers

    /// Stops and drops the shared haptics engine; the next pulse starts a fresh one.
    private func releaseHapticsEngine() {
        let engine = hapticsEngine
        hapticsEngine = nil
        Task {
            do {
                try await engine?.stop()
            } catch {
                logger.debug("Failed to stop haptics engine: \(String(describing: error))")
            }
        }
    }

    /// Play a single transient pulse using an AHAP dictionary via Core Haptics.
    private func playPulse(intensity: Float, sharpness: Float, duration: Double) {
        guard let controller = self.controller, let haptics = controller.haptics else {
            logger.debug("Haptics unavailable on controller; skipping pulse")
            return
        }

        // Lazily create and start a retained engine
        if hapticsEngine == nil {
            // Prefer the right handle where the face buttons are located on DualSense
            hapticsEngine =
                haptics.createEngine(withLocality: .all)
                ?? haptics.createEngine(withLocality: .default)
            do {
                try hapticsEngine?.start()
            } catch {
                logger.error(
                    "Failed to start controller haptics engine: \(String(describing: error))")
                hapticsEngine = nil
                return
            }
        }

        guard let engine = hapticsEngine else { return }

        do {
            let pattern: CHHapticPattern
            if duration > 0 {
                // Use a continuous event for a stronger, longer pulse
                let event = CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: 0,
                    duration: duration)
                pattern = try CHHapticPattern(events: [event], parameters: [])
            } else {
                // Short transient tap
                let event = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: 0)
                pattern = try CHHapticPattern(events: [event], parameters: [])
            }

            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: 0)
        } catch {
            logger.error("Failed to play controller haptic: \(String(describing: error))")
            // The engine may have been stopped by the system; the next pulse starts a new one.
            releaseHapticsEngine()
        }
    }

    /// Schedule pulses at absolute offsets from now using ContinuousClock for precise timing.
    private func playCountdown(
        times: [(seconds: Double, intensity: Float, sharpness: Float, duration: Double)]
    ) async {
        let clock = ContinuousClock()
        let start = clock.now
        for (sec, intensity, sharpness, duration) in times {
            let deadline = start.advanced(by: .seconds(sec))
            do {
                try await clock.sleep(until: deadline)
            } catch {
                // Cancelled or interrupted
                return
            }
            // We are on @MainActor; safe to touch controller.
            playPulse(intensity: intensity, sharpness: sharpness, duration: duration)
        }
        // Ensure the final pulse (especially continuous) has time to complete before stopping the engine
        if let last = times.last, last.duration > 0 {
            try? await Task.sleep(for: .seconds(last.duration))
        }
        // After finishing the sequence, stop and release the engine
        releaseHapticsEngine()
    }
}

extension SixAxisJoystick {
    static func mock() -> SixAxisJoystick {
        let joystick = SixAxisJoystick()

        for axis in joystick.axises {
            axis.value = UInt8(arc4random_uniform(UInt32(UInt8.max)))
        }

        return joystick
    }
}
