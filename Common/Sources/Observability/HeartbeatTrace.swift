import Foundation
import Tracing

/// Both ends use the same random request ID. Keep about 1% of healthy renewals,
/// but decide only after the full result (including decoding) is known.
/// A failed renewal outside the sample gets a backdated root at each end.
/// The request ID joins them even when there was no trace on the wire.
package struct HeartbeatTrace {
    package static let header = "x-request-id"
    package let id: UUID
    package let sampled: Bool
    private let start = DefaultTracerClock.now
    private let clock = ContinuousClock.now

    package init(id: UUID = UUID()) {
        self.id = id
        // The first 32 bits of a v4 UUID are random, unaffected by version/variant.
        let bytes = id.uuid
        let prefix =
            UInt32(bytes.0) << 24 | UInt32(bytes.1) << 16 | UInt32(bytes.2) << 8 | UInt32(bytes.3)
        sampled = prefix % 100 == 0
    }

    /// Without a parent MongoKitten starts three independent sampled roots per
    /// renewal. Give its work the selected server span or a local, unsampled
    /// W3C context. The handler still observes throws and reports them outside
    /// this scope, even when the database spans themselves were suppressed.
    @TaskLocal static var databaseParent: ServiceContext?

    package func withDatabaseTracing<T: Sendable>(
        serverSpan: (any Span)?, operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        if let serverSpan {
            return try await ServiceContext.$current.withValue(
                serverSpan.context, operation: operation)
        }
        let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let parent = serviceContext(traceparent: "00-\(token)-\(token.suffix(16))-00")
        return try await Self.$databaseParent.withValue(parent, operation: operation)
    }

    package func finish(
        name: String, kind: SpanKind, character: String?, status: Int?,
        error: (any Error)? = nil, parent: ServiceContext = .topLevel,
        existing: (any Span)? = nil
    ) {
        let failed = error != nil || status != 200
        let slow = clock.duration(to: .now) >= .seconds(1)
        guard sampled || failed || slow || existing != nil else { return }
        let span =
            existing ?? startSpan(name, context: parent, ofKind: kind, at: start)
        defer { span.end() }
        span.attributes["http.request.method"] = "POST"
        if kind == .server { span.attributes["http.route"] = name }
        span.attributes["http.request.id"] = id.uuidString
        span.attributes["http.response.status_code"] = status
        if let character, character.utf8.count <= 128, character.hasPrefix("character:") {
            span.attributes["agent.character_id"] = character
        }
        span.attributes["heartbeat.slow"] = slow
        if failed {
            span.setStatus(.init(code: .error))
            // swift-otel otherwise formats the raw error, which can include a
            // rejected session ID or response body. Retain the type and HTTP status.
            if let error {
                let type = String(describing: Swift.type(of: error))
                span.attributes["error.type"] = type
                span.recordError(error, attributes: ["exception.message": .string(type)])
            }
        }
    }
}

/// World only. swift-otel's dropped span has a top-level context. MongoKitten
/// explicitly passes that context to a nested Find, which otherwise escapes
/// sampling as a new root. Keep the unsampled parent for the duration of this
/// task's database call, including children that pass an explicit context.
struct HeartbeatDatabaseTracer<Base: Tracer>: Tracer {
    let base: Base

    func startSpan<Instant: TracerInstant>(
        _ operationName: String, context: @autoclosure () -> ServiceContext, ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant, function: String, file fileID: String, line: UInt
    ) -> Base.Span {
        base.startSpan(
            operationName, context: HeartbeatTrace.databaseParent ?? context(),
            ofKind: kind, at: instant(), function: function, file: fileID, line: line)
    }

    func activeSpan(identifiedBy context: ServiceContext) -> Base.Span? {
        base.activeSpan(identifiedBy: context)
    }

    func forceFlush() { base.forceFlush() }

    func inject<I: Injector>(
        _ context: ServiceContext, into carrier: inout I.Carrier, using injector: I
    ) {
        base.inject(context, into: &carrier, using: injector)
    }

    func extract<E: Extractor>(
        _ carrier: E.Carrier, into context: inout ServiceContext, using extractor: E
    ) {
        base.extract(carrier, into: &context, using: extractor)
    }
}
