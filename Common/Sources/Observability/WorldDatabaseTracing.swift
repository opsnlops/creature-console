import Foundation
import Tracing

/// MongoKitten starts independent roots for calls without a parent. Only
/// suppress these spans within a call whose outcome the caller always checks.
package enum WorldDatabaseTracing {
    @TaskLocal static var databaseParent: ServiceContext?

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
/// A cursor's round-trip spans are never recorded: the cursor's own span covers them.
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
        return base.startSpan(
            operationName, context: parent, ofKind: kind, at: instant(), function: function,
            file: fileID, line: line)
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
