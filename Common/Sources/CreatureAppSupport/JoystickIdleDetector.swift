import Foundation

/// Decides when a live joystick stream has been left alone long enough to end it (issue #326).
///
/// While a Console streams to a creature it sends a frame on every event-loop tick, whether or
/// not anyone is touching the joystick, and the server refuses to schedule any animation on a
/// streamed creature. A forgotten stream therefore locks that creature out indefinitely. This
/// detector watches the joystick input and says when the stream has been unattended for the
/// configured time.
///
/// **Activity** is a meaningful change in the input:
/// - an axis moving more than `axisDeadband` away from where it was at the last activity, or
/// - a button press (the down edge; a button that stays held is not activity).
///
/// Axes are compared against an *anchor*, the values at the last activity, rather than against
/// the previous frame. Noise and very slow drift never add up to activity, while a deliberate
/// slow movement does as soon as it leaves the deadband. A change in the number of axes (a
/// joystick connecting or going away) only re-anchors: a flaky USB link must not keep a stream
/// alive forever.
///
/// **A stop is always warned first.** The first time the stream is due a warning, the detector
/// sets a stop deadline at least `warningLead` away, even if the timeout has already passed
/// (the setting was lowered, or the app was suspended). Activity, a reset, or the setting being
/// turned off or raised withdraws the warning.
///
/// The detector is a plain value: keep it inside the actor that runs the event loop, feed it
/// every tick with `observe(axes:buttons:at:)`, and act on `evaluate(at:timeout:)`.
public struct JoystickIdleDetector: Sendable {

    /// What the owner should do after an `evaluate(at:timeout:)`.
    public enum Action: Sendable, Equatable {
        /// Nothing to do.
        case none
        /// Start warning: the stream will stop in `remaining` unless the joystick moves.
        /// Returned once per warning.
        case warn(remaining: Duration)
        /// The warning ran out. The stream has been idle for `idleFor`. Stop it.
        case stop(idleFor: Duration)
    }

    /// What counted as activity, for logging.
    public enum Input: Sendable, Equatable, CustomStringConvertible {
        /// Axis `index` moved `delta` (out of 255) from its anchor.
        case axis(index: Int, delta: Int)
        /// Button `index` was pressed.
        case button(index: Int)

        public var description: String {
            switch self {
            case .axis(let index, let delta): "axis \(index) moved \(delta)"
            case .button(let index): "button \(index) pressed"
            }
        }
    }

    /// How far (out of 255) an axis must move from its anchor to count as activity.
    public let axisDeadband: UInt8

    /// The least warning a stop ever gets.
    public let warningLead: Duration

    /// When the joystick last showed activity, or the detector was last reset.
    public private(set) var lastActivity: ContinuousClock.Instant

    /// When the stream will be stopped, while a warning is in progress.
    public private(set) var stopDeadline: ContinuousClock.Instant?

    /// Whether a warning is in progress. When this turns `false` without a stop, the owner
    /// should end whatever it shows for the warning.
    public var isWarning: Bool { stopDeadline != nil }

    /// Axis values at the last activity. `nil` until the first sample after a reset.
    private var anchorAxes: [UInt8]?

    /// Button states from the previous sample, for edge detection. `nil` until the first
    /// sample after a reset, so a button already held when the stream starts is not a press.
    private var previousButtons: [Bool]?

    public init(
        axisDeadband: UInt8 = 8,
        warningLead: Duration = StreamingIdleStop.warningLead,
        now: ContinuousClock.Instant
    ) {
        self.axisDeadband = axisDeadband
        self.warningLead = warningLead
        self.lastActivity = now
    }

    /// Restarts the idle clock as if the joystick had just been touched, withdraws any warning,
    /// and forgets the anchor so the next sample becomes the new one. Call it when a stream
    /// starts.
    public mutating func reset(at now: ContinuousClock.Instant) {
        lastActivity = now
        stopDeadline = nil
        anchorAxes = nil
        previousButtons = nil
    }

    /// Feeds one sample of joystick input. Returns what counted as activity, or `nil`.
    @discardableResult
    public mutating func observe(
        axes: [UInt8], buttons: [Bool], at now: ContinuousClock.Instant
    ) -> Input? {
        var input: Input?

        if let anchor = anchorAxes, anchor.count == axes.count {
            let deadband = Int(axisDeadband)
            for (index, (old, new)) in zip(anchor, axes).enumerated() {
                let delta = abs(Int(new) - Int(old))
                if delta > deadband {
                    input = .axis(index: index, delta: delta)
                    break
                }
            }
        } else {
            // First sample, or a joystick came or went: re-anchor, but that alone isn't activity.
            anchorAxes = axes
        }

        if input == nil, let previous = previousButtons, previous.count == buttons.count {
            for (index, (wasPressed, isPressed)) in zip(previous, buttons).enumerated()
            where isPressed && !wasPressed {
                input = .button(index: index)
                break
            }
        }
        previousButtons = buttons

        if input != nil {
            lastActivity = now
            anchorAxes = axes
            stopDeadline = nil
        }
        return input
    }

    /// How long the joystick has gone without activity.
    public func idleDuration(at now: ContinuousClock.Instant) -> Duration {
        lastActivity.duration(to: now)
    }

    /// Decides what to do now. A `nil` timeout means auto-stop is off: the answer is `.none`,
    /// and any warning in progress is withdrawn.
    public mutating func evaluate(
        at now: ContinuousClock.Instant, timeout: Duration?
    ) -> Action {
        let idle = idleDuration(at: now)
        guard let timeout, idle >= timeout - warningLead else {
            // Not due a warning (any more): the setting was turned off or raised.
            stopDeadline = nil
            return .none
        }

        if let stopDeadline {
            return now >= stopDeadline ? .stop(idleFor: idle) : .none
        }

        let remaining = max(timeout - idle, warningLead)
        stopDeadline = now + remaining
        return .warn(remaining: remaining)
    }
}

/// The operator's setting for `JoystickIdleDetector`: how many minutes an unattended stream may
/// run before the Console stops it. Stored as one integer in `UserDefaults`; 0 turns it off.
public enum StreamingIdleStop {

    /// The `UserDefaults` key.
    public static let minutesKey = "streamingIdleStopMinutes"

    /// Ten minutes: far longer than any pause in real puppeteering, short enough that a
    /// forgotten stream doesn't silence the flock for an evening.
    public static let defaultMinutes = 10

    /// The longest timeout honoured: a day. Anything stored beyond it is treated as damaged.
    public static let maximumMinutes = 24 * 60

    /// The values the settings picker offers. 0 is "Off", for filming.
    public static let choices = [0, 2, 5, 10, 15, 30, 60]

    /// How long the operator is warned before a stop.
    public static let warningLead = Duration.seconds(30)

    /// The stored setting. A missing key reads as the default (not as 0, which is "Off"), and
    /// so does anything outside `0...maximumMinutes`: a damaged value must not crash the
    /// event loop or quietly switch the safety off.
    public static func storedMinutes(in defaults: UserDefaults) -> Int {
        guard let minutes = defaults.object(forKey: minutesKey) as? Int,
            (0...maximumMinutes).contains(minutes)
        else { return defaultMinutes }
        return minutes
    }

    /// The timeout for a setting, or `nil` when auto-stop is off. Clamped to `maximumMinutes`
    /// so the arithmetic can't overflow, whatever the caller passes.
    public static func timeout(minutes: Int) -> Duration? {
        minutes > 0 ? .seconds(min(minutes, maximumMinutes) * 60) : nil
    }

    /// The picker's label for a setting.
    public static func label(minutes: Int) -> String {
        switch minutes {
        case ...0: "Off"
        case 1: "1 minute"
        default: "\(minutes) minutes"
        }
    }
}
