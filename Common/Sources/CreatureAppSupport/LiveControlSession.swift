import Foundation
import Tracing

/// Why a live-control stream ended: the answer to "why did streaming stop?" (#328).
public enum LiveControlEndReason: String, Sendable, CaseIterable {
    /// Someone turned live control off: the creature's stream button, or a storyboard tile.
    case manual
    /// Nobody touched the joystick for the idle-stop timeout (#326).
    case idleTimeout = "idle_timeout"
    /// A recording finished, and its stream with it.
    case recordingEnd = "recording_end"
    /// Live control moved straight to another creature.
    case creatureSwitch = "creature_switch"
    /// A new stream started (a recording's) without the old one being stopped first.
    case superseded
}

/// One live-control session, from the first stream frame to the last, as one span:
/// `CreatureManager.liveControlSession` (#328). The 50 Hz frames themselves are never spans.
///
/// The span is a root span, so a session is a trace of its own and searchable by creature.
/// Attributes:
/// - `creature.id`, `creature.name`, `streaming.universe`, `joystick.kind`, `app.platform`
/// - `streaming.end_reason`: a ``LiveControlEndReason``
/// - `streaming.idle_stop.timeout_s`: the idle-stop timeout when the stream ended, 0 when off
/// - `streaming.idle_ms`: how long the joystick had been idle when the stream ended
/// - `streaming.idle_stop.warned`: whether the idle-stop warning ran at any point
/// - `streaming.duration_ms`
///
/// Events: `idle_stop.warning_started` and `idle_stop.averted` (the joystick moved in time,
/// with `streaming.idle_stop.averted_by` saying how).
///
/// A stream starts synchronously, before the creature's name or the joystick is known, so
/// those two arrive afterwards through ``setCreatureName(_:)`` and ``setJoystickKind(_:)``.
public struct LiveControlSession: Sendable {
    public static let spanName = "CreatureManager.liveControlSession"

    public let creatureID: String
    private let span: any Span
    private let started: ContinuousClock.Instant
    public private(set) var warned = false
    private var warningActive = false

    /// Starts the span. `now` is the stream's start on the clock the idle detector uses.
    public init(
        creatureID: String, universe: Int, platform: String = LiveControlSession.platform,
        now: ContinuousClock.Instant = .now
    ) {
        self.creatureID = creatureID
        self.started = now
        span = startSpan(Self.spanName, context: .topLevel)
        span.attributes["creature.id"] = creatureID
        span.attributes["streaming.universe"] = universe
        span.attributes["app.platform"] = platform
    }

    public func setCreatureName(_ name: String) {
        span.attributes["creature.name"] = name
    }

    /// Which joystick drives the stream, e.g. "six_axis" or "acw".
    public func setJoystickKind(_ kind: String) {
        span.attributes["joystick.kind"] = kind
    }

    /// The idle-stop warning began: the stream stops in `remaining` unless the joystick moves.
    public mutating func idleWarningStarted(remaining: Duration) {
        warned = true
        warningActive = true
        span.addEvent(
            SpanEvent(
                name: "idle_stop.warning_started",
                attributes: [
                    "streaming.idle_stop.remaining_ms": .int64(Int64(Self.milliseconds(remaining)))
                ]))
    }

    /// The warning ended without stopping the stream: `reason` says what kept it going. Only
    /// counts when a warning was running.
    public mutating func idleWarningAverted(reason: String) {
        guard warningActive else { return }
        warningActive = false
        span.addEvent(
            SpanEvent(
                name: "idle_stop.averted",
                attributes: ["streaming.idle_stop.averted_by": .string(reason)]))
    }

    /// Ends the span. Call once; the session is over afterwards.
    ///
    /// - Parameters:
    ///   - idleTimeout: the idle-stop timeout in force, nil when idle-stop is off
    ///   - idleFor: how long the joystick had been idle
    public func end(
        reason: LiveControlEndReason, idleTimeout: Duration?, idleFor: Duration,
        now: ContinuousClock.Instant = .now
    ) {
        span.attributes["streaming.end_reason"] = reason.rawValue
        span.attributes["streaming.idle_stop.timeout_s"] =
            idleTimeout.map { Int(($0 / .seconds(1)).rounded()) } ?? 0
        span.attributes["streaming.idle_ms"] = Self.milliseconds(idleFor)
        span.attributes["streaming.idle_stop.warned"] = warned
        span.attributes["streaming.duration_ms"] = Self.milliseconds(now - started)
        span.end()
    }

    /// "macOS", "iOS" or "tvOS".
    public static var platform: String {
        #if os(tvOS)
            "tvOS"
        #elseif os(iOS)
            "iOS"
        #elseif os(macOS)
            "macOS"
        #else
            "unknown"
        #endif
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int((duration / .milliseconds(1)).rounded())
    }
}
