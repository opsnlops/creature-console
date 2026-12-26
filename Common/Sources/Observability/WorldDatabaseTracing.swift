import Foundation
import Tracing

/// MongoKitten starts independent roots for calls without a parent. Only
/// suppress these spans within a call whose outcome the caller always checks.
package enum WorldDatabaseTracing {
    @TaskLocal static var databaseParent: ServiceContext?
    /// Set while a kept event's database calls run: every span they start carries it as
    /// Honeycomb's `SampleRate`, so counts and rates stand for all the events (#347).
    @TaskLocal static var databaseSampleRate: Int?

    /// Whether this task is inside a ``DatabaseSpanSample`` or ``withoutSpans`` scope, kept or
    /// not. Lets a test confirm that every database call of an event runs inside one.
    package static var isScoped: Bool { databaseParent != nil || databaseSampleRate != nil }

    package static func withoutSpans<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        try await Self.$databaseParent.withValue(unsampled()) { try await operation() }
    }

    /// A parent the sampler drops, so a span started under it is never recorded.
    static func unsampled() -> ServiceContext {
        let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return serviceContext(traceparent: "00-\(token)-\(token.suffix(16))-00")
    }

    /// The cursor operations whose own span, `Find<ns>` or `Aggregate<ns>`, covers the whole
    /// query: it lasts until the cursor is drained, and records the error of the first command
    /// and of every `getMore`.
    private static let cursorOperations = ["Find<", "Aggregate<"]

    /// MongoKitten also starts a span for each round trip inside a cursor operation:
    /// `MongoKitten.Find<ns>` for the first batch and `MongoKitten.Find<ns>.getMore` for each
    /// one after. Under the cursor's span they repeat it, and were World's largest share of
    /// spans (#345). Other `MongoKitten.` spans - inserts, updates, find-and-modify - are the
    /// only span for their operation, and stay.
    static func isCursorRoundTrip(_ operationName: String) -> Bool {
        guard operationName.hasPrefix("MongoKitten.") else { return false }
        let operation = operationName.dropFirst("MongoKitten.".count)
        return cursorOperations.contains { operation.hasPrefix($0) }
    }
}

/// Keeps the database spans of one World event in `rate` (#347). Every event made 7 of them -
/// dedupe finds, the sequence counter, the insert, the fact writes, the processing marker - the
/// same way each time, and a failure among them already throws through `world.event.accept`.
/// Decided once per event, so a kept event's trace is whole; its spans carry `SampleRate` so
/// Honeycomb weights them for the events whose spans were dropped.
package struct DatabaseSpanSample: Sendable {
    /// One event in ten, the rate creature-server samples its idle work at.
    package static let worldEventRate = 10

    package let rate: Int
    package let kept: Bool

    package init(rate: Int, kept: Bool) {
        self.rate = max(1, rate)
        self.kept = kept
    }

    /// Draws for one event: kept with probability 1 in `rate`.
    package static func draw(oneIn rate: Int = worldEventRate) -> Self {
        let rate = max(1, rate)
        return Self(rate: rate, kept: Int.random(in: 0..<rate) == 0)
    }

    /// Runs one database call of the event: its spans are recorded with `SampleRate` when the
    /// event was kept, and never otherwise.
    package func run<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        guard kept else { return try await WorldDatabaseTracing.withoutSpans(operation) }
        return try await WorldDatabaseTracing.$databaseSampleRate.withValue(rate) {
            try await operation()
        }
    }
}

/// Never export a rejected payload or a database error message with private data.
package func recordSanitizedError(_ error: any Error, on span: any Span) {
    let type = String(describing: Swift.type(of: error))
    span.attributes["error.type"] = type
    span.recordError(error, attributes: ["exception.message": .string(type)])
}

/// World only. swift-otel's dropped span has a top-level context. MongoKitten
/// explicitly passes that context to a nested Find, which otherwise escapes
/// sampling as a new root. Keep the unsampled parent for the duration of this
/// task's database call, including children that pass an explicit context.
/// A cursor's round-trip spans are never recorded: the cursor's own span covers them. Spans of
/// a sampled event's database calls carry its `SampleRate`.
struct WorldDatabaseTracer<Base: Tracer>: Tracer {
    let base: Base

    func startSpan<Instant: TracerInstant>(
        _ operationName: String, context: @autoclosure () -> ServiceContext, ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant, function: String, file fileID: String, line: UInt
    ) -> Base.Span {
        let parent =
            WorldDatabaseTracing.databaseParent
            ?? (WorldDatabaseTracing.isCursorRoundTrip(operationName)
                ? WorldDatabaseTracing.unsampled() : context())
        let span = base.startSpan(
            operationName, context: parent, ofKind: kind, at: instant(), function: function,
            file: fileID, line: line)
        if WorldDatabaseTracing.databaseParent == nil,
            let rate = WorldDatabaseTracing.databaseSampleRate
        {
            span.attributes["SampleRate"] = rate
        }
        return span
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
