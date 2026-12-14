import Foundation
import Tracing

/// MongoKitten starts independent roots for calls without a parent. Only
/// suppress these spans within a call whose outcome the caller always checks.
package enum WorldDatabaseTracing {
    @TaskLocal static var databaseParent: ServiceContext?

    package static func withoutSpans<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async rethrows -> T {
        let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let parent = serviceContext(traceparent: "00-\(token)-\(token.suffix(16))-00")
        return try await Self.$databaseParent.withValue(parent) { try await operation() }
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
struct WorldDatabaseTracer<Base: Tracer>: Tracer {
    let base: Base

    func startSpan<Instant: TracerInstant>(
        _ operationName: String, context: @autoclosure () -> ServiceContext, ofKind kind: SpanKind,
        at instant: @autoclosure () -> Instant, function: String, file fileID: String, line: UInt
    ) -> Base.Span {
        base.startSpan(
            operationName, context: WorldDatabaseTracing.databaseParent ?? context(),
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
