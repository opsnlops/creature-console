import Foundation
import TestTracing
import Testing

@testable import creature_world

@Test("Idle polls are sampled, while slow polls, actions, and every failure survive")
func backgroundCheckTracing() async throws {
    let tracer = testTracer
    let check = WorldBackgroundCheck.sessions
    let before = tracer.finishedSpans.filter { $0.operationName == check.rawValue }.count
    try await check.run(sampled: false) { 0 }
    #expect(tracer.finishedSpans.filter { $0.operationName == check.rawValue }.count == before)
    try await check.run(sampled: true) { 0 }
    try await check.run(sampled: false) { 3 }
    try await check.run(sampled: false) {
        try await Task.sleep(for: .seconds(1))
        return 0
    }
    let writeError = MongoWriteError(writeCode: 121, concernCode: 64)
    await #expect(throws: writeError) {
        try await check.run(sampled: false) { throw writeError }
    }
    let spans = tracer.finishedSpans.filter { $0.operationName == check.rawValue }.dropFirst(before)
    #expect(spans.count == 4)
    #expect(spans.first?.attributes.get("world.check.actions") == .int64(0))
    #expect(spans.contains { $0.attributes.get("world.check.actions") == .int64(3) })
    #expect(spans.contains { $0.attributes.get("world.check.slow") == .bool(true) })
    let failed = try #require(spans.last)
    #expect(failed.status?.code == .error)
    #expect(failed.attributes.get("mongodb.write.code") == .int64(121))
    #expect(failed.attributes.get("mongodb.write_concern.code") == .int64(64))
}

@Test("Database read failures escape the quiet scope and omit the private message")
func quietReadFailure() async throws {
    struct ProbeFailure: Error, Equatable { let message: String }
    let tracer = testTracer
    let failure = ProbeFailure(message: "private-canary")
    for check in [WorldBackgroundCheck.floors, .database, .calendar, .orders] {
        await #expect(throws: failure) {
            switch check {
            case .calendar, .orders:
                try await check.snapshot { throw failure } as Int
            default:
                try await check.run(sampled: false) {
                    try await check.read { throw failure }
                }
            }
        }
        let span = try #require(
            tracer.finishedSpans.last {
                $0.operationName == check.rawValue
                    && $0.attributes.get("error.type") == .string("ProbeFailure")
            })
        #expect(span.status?.code == .error)
        #expect(span.errors.first?.attributes.get("exception.message") == .string("ProbeFailure"))
    }
}
