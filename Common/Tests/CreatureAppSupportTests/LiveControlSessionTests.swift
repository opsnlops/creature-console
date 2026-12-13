import Foundation
import InMemoryTracing
import TestTracing
import Testing
import Tracing

@testable import CreatureAppSupport

/// The process's one tracer (#249). Every test finds its own span by a creature id nobody else
/// uses, so suites running side by side never read each other's.
private func span(for creatureID: String) -> FinishedInMemorySpan? {
    testTracer.finishedSpans.first {
        $0.operationName == LiveControlSession.spanName
            && $0.attributes.get("creature.id") == .string(creatureID)
    }
}

@Suite("Live-control session span")
struct LiveControlSessionTests {
    init() { _ = testTracer }

    private func makeSession(_ id: String, at start: ContinuousClock.Instant) -> LiveControlSession
    {
        let session = LiveControlSession(
            creatureID: id, universe: 7, platform: "macOS", now: start)
        session.setCreatureName("Mango")
        session.setJoystickKind("six_axis")
        return session
    }

    @Test("records who was streamed, and why and when the stream ended")
    func recordsSessionAttributes() throws {
        let id = UUID().uuidString
        let start = ContinuousClock.now
        let session = makeSession(id, at: start)
        session.end(
            reason: .idleTimeout, idleTimeout: .seconds(600), idleFor: .milliseconds(600_250),
            now: start + .seconds(900))

        let finished = try #require(span(for: id))
        let attributes = finished.attributes
        #expect(attributes.get("creature.name") == .string("Mango"))
        #expect(attributes.get("streaming.universe") == .int64(7))
        #expect(attributes.get("joystick.kind") == .string("six_axis"))
        #expect(attributes.get("app.platform") == .string("macOS"))
        #expect(attributes.get("streaming.end_reason") == .string("idle_timeout"))
        #expect(attributes.get("streaming.idle_stop.timeout_s") == .int64(600))
        #expect(attributes.get("streaming.idle_ms") == .int64(600_250))
        #expect(attributes.get("streaming.idle_stop.warned") == .bool(false))
        #expect(attributes.get("streaming.duration_ms") == .int64(900_000))
        #expect(finished.events.isEmpty)
    }

    @Test("is a root span: a session is a trace of its own")
    func isRootSpan() throws {
        let id = UUID().uuidString
        withSpan("some caller") { _ in
            makeSession(id, at: .now).end(
                reason: .manual, idleTimeout: nil, idleFor: .zero)
        }
        let finished = try #require(span(for: id))
        #expect(finished.parentSpanID == nil)
    }

    @Test("idle-stop off reports a timeout of 0")
    func idleStopOff() throws {
        let id = UUID().uuidString
        makeSession(id, at: .now).end(reason: .manual, idleTimeout: nil, idleFor: .seconds(3))
        let finished = try #require(span(for: id))
        #expect(finished.attributes.get("streaming.idle_stop.timeout_s") == .int64(0))
        #expect(finished.attributes.get("streaming.end_reason") == .string("manual"))
    }

    @Test("a warning the joystick answered is recorded as started, then averted")
    func warningAverted() throws {
        let id = UUID().uuidString
        var session = makeSession(id, at: .now)
        session.idleWarningStarted(remaining: .seconds(30))
        session.idleWarningAverted(reason: "joystick input (axis 2)")
        // A second "averted" with no warning running is not an event.
        session.idleWarningAverted(reason: "joystick input (axis 2)")
        session.end(reason: .creatureSwitch, idleTimeout: .seconds(600), idleFor: .seconds(1))

        let finished = try #require(span(for: id))
        #expect(finished.events.map(\.name) == ["idle_stop.warning_started", "idle_stop.averted"])
        #expect(
            finished.events.first?.attributes.get("streaming.idle_stop.remaining_ms")
                == .int64(30_000))
        #expect(
            finished.events.last?.attributes.get("streaming.idle_stop.averted_by")
                == .string("joystick input (axis 2)"))
        #expect(finished.attributes.get("streaming.idle_stop.warned") == .bool(true))
        #expect(finished.attributes.get("streaming.end_reason") == .string("creature_switch"))
    }

    @Test("an averted with no warning before it records nothing")
    func avertedWithoutWarning() throws {
        let id = UUID().uuidString
        var session = makeSession(id, at: .now)
        session.idleWarningAverted(reason: "recording started")
        session.end(reason: .recordingEnd, idleTimeout: .seconds(600), idleFor: .zero)

        let finished = try #require(span(for: id))
        #expect(finished.events.isEmpty)
        #expect(finished.attributes.get("streaming.idle_stop.warned") == .bool(false))
        #expect(finished.attributes.get("streaming.end_reason") == .string("recording_end"))
    }

    @Test("a name or joystick never learned is left off, not guessed")
    func unresolvedDetailsAreAbsent() throws {
        let id = UUID().uuidString
        LiveControlSession(creatureID: id, universe: 1).end(
            reason: .manual, idleTimeout: nil, idleFor: .zero)
        let finished = try #require(span(for: id))
        #expect(finished.attributes.get("creature.name") == nil)
        #expect(finished.attributes.get("joystick.kind") == nil)
    }

    @Test("end reasons use the names Honeycomb queries filter on")
    func endReasonNames() {
        #expect(
            LiveControlEndReason.allCases.map(\.rawValue) == [
                "manual", "idle_timeout", "recording_end", "creature_switch", "superseded",
            ])
    }
}
