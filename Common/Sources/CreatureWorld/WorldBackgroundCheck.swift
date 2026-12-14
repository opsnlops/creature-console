import Foundation
import Observability
import Tracing

/// Sample only fast, idle polls. Work performed as a result of a poll
/// (writes, events, recovery) keeps its ordinary database tracing.
enum WorldBackgroundCheck: String, Sendable {
    case calendar = "world.calendar.read"
    case orders = "world.orders.read"
    case sessions = "world.sessions.sweep"
    case floors = "world.scenes.sweep"
    case database = "world.mongodb.health"

    @TaskLocal private static var current: Self?

    func read<T: Sendable>(_ operation: @Sendable () async throws -> T) async rethrows -> T {
        guard Self.current == self else { return try await operation() }
        return try await WorldDatabaseTracing.withoutSpans(operation)
    }

    @discardableResult
    func run(
        sampled: Bool = Int.random(in: 0..<100) == 0,
        _ operation: @Sendable () async throws -> Int
    ) async throws -> Int {
        try await measure(sampled: sampled, actions: { $0 }) {
            try await Self.$current.withValue(self) { try await operation() }
        }
    }

    /// Only for reads. Once the snapshot is returned, all rule decisions,
    /// event acceptance, and writes execute outside the suppressed scope.
    func snapshot<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await measure(sampled: Int.random(in: 0..<100) == 0, actions: { _ in nil }) {
            try await WorldDatabaseTracing.withoutSpans(operation)
        }
    }

    private func measure<T: Sendable>(
        sampled: Bool, actions: (T) -> Int?, operation: () async throws -> T
    ) async throws -> T {
        let start = DefaultTracerClock.now
        let clock = ContinuousClock.now
        let result: Result<T, any Error>
        do {
            result = .success(try await operation())
        } catch {
            result = .failure(error)
        }
        let slow = clock.duration(to: .now) >= .seconds(1)
        if case .success(let value) = result, !sampled, !slow, (actions(value) ?? 0) == 0 {
            return value
        }
        let span = startSpan(rawValue, context: .topLevel, ofKind: .internal, at: start)
        defer { span.end() }
        span.attributes["world.check.slow"] = slow
        switch result {
        case .success(let value):
            span.attributes["world.check.actions"] = actions(value)
            return value
        case .failure(let error):
            span.setStatus(.init(code: .error))
            recordSanitizedError(error, on: span)
            if let write = error as? MongoWriteError {
                span.attributes["mongodb.write.code"] = write.writeCode
                span.attributes["mongodb.write_concern.code"] = write.concernCode
            }
            throw error
        }
    }
}
