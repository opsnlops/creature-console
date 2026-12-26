import Foundation
import InMemoryTracing
import Testing
import Tracing

@testable import Observability

@Suite("Telemetry given in code, not the environment")
struct OTLPExporterSettingsTests {
    @Test("Each signal's endpoint is the base plus its path, as the spec derives it")
    func signalEndpoints() throws {
        let bare = OTLPExporterSettings(
            endpoint: try #require(URL(string: "https://api.honeycomb.io")))
        #expect(bare.endpoint(for: "traces") == "https://api.honeycomb.io/v1/traces")
        #expect(bare.endpoint(for: "logs") == "https://api.honeycomb.io/v1/logs")
        // A trailing slash or a path of its own - a collector behind a proxy - is kept.
        let slashed = OTLPExporterSettings(
            endpoint: try #require(URL(string: "http://collector.local:4318/otel/")))
        #expect(slashed.endpoint(for: "metrics") == "http://collector.local:4318/otel/v1/metrics")
    }

    @Test("Headers go out sorted, the same every launch")
    func headersSorted() throws {
        let settings = OTLPExporterSettings(
            endpoint: try #require(URL(string: "https://api.honeycomb.io")),
            headers: ["x-honeycomb-team": "key", "x-honeycomb-dataset": "bridge"])
        #expect(settings.headerPairs.map(\.0) == ["x-honeycomb-dataset", "x-honeycomb-team"])
    }

    @Test("A traceparent's trace id, and nothing from a malformed one")
    func traceIDs() {
        #expect(
            traceID(ofTraceparent: "00-68e09f1d38623f1fb1c7e3f80754a346-9080318972528e6b-01")
                == "68e09f1d38623f1fb1c7e3f80754a346")
        #expect(traceID(ofTraceparent: "not a traceparent") == nil)
    }
}

@Test("Only a quiet heartbeat overrides a nested driver's explicit root context")
func heartbeatDatabaseParent() async throws {
    enum Marker: ServiceContextKey { typealias Value = String }
    var context = ServiceContext.topLevel
    context[Marker.self] = "driver"
    let driver = context
    let tracer = WorldDatabaseTracer(base: NoOpTracer())
    let trace = HeartbeatTrace(
        id: try #require(UUID(uuidString: "00000001-0000-4000-8000-000000000001")))
    await trace.withDatabaseTracing(serverSpan: nil) {
        let child = tracer.startSpan("nested", context: driver)
        #expect(child.context[Marker.self] == nil)
        child.end()
    }
    let ordinary = tracer.startSpan("ordinary", context: driver)
    #expect(ordinary.context[Marker.self] == "driver")
    ordinary.end()
}

@Suite("World records one span per cursor query (#345)")
struct CursorRoundTripTests {
    @Test(
        "MongoKitten's round trips inside a cursor are dropped",
        arguments: [
            "MongoKitten.Find<creature_world.facts>",
            "MongoKitten.Find<creature_world.facts>.getMore",
            "MongoKitten.Aggregate<creature_world.facts>",
            "MongoKitten.Aggregate<creature_world.facts>.getMore",
        ])
    func roundTripsDropped(name: String) {
        #expect(WorldDatabaseTracing.isCursorRoundTrip(name))
    }

    @Test(
        "The cursor's own span, and every other operation's only span, are kept",
        arguments: [
            "Find<creature_world.facts>",
            "Aggregate<creature_world.facts>",
            "MongoKitten.Insert<creature_world.world_events>",
            "MongoKitten.FindAndModify<creature_world.facts>",
            "MongoKitten.UpdateMany<creature_world.facts>",
            "MongoKitten.Upsert<creature_world.scenes>",
            "MongoKitten.AuthenticateSASL",
            "world.event.accept",
        ])
    func othersKept(name: String) {
        #expect(!WorldDatabaseTracing.isCursorRoundTrip(name))
    }

    @Test("A round trip starts under a parent the sampler drops; its siblings keep the caller's")
    func roundTripParent() {
        enum Marker: ServiceContextKey { typealias Value = String }
        var caller = ServiceContext.topLevel
        caller[Marker.self] = "caller"
        let tracer = WorldDatabaseTracer(base: NoOpTracer())

        let roundTrip = tracer.startSpan(
            "MongoKitten.Find<creature_world.facts>.getMore", context: caller)
        #expect(roundTrip.context[Marker.self] == nil)
        roundTrip.end()

        let write = tracer.startSpan(
            "MongoKitten.Insert<creature_world.world_events>", context: caller)
        #expect(write.context[Marker.self] == "caller")
        write.end()
    }
}

@Suite("World keeps the database spans of one event in ten (#347)")
struct DatabaseSpanSampleTests {
    enum Marker: ServiceContextKey { typealias Value = String }

    @Test("A kept event's database spans carry its SampleRate and keep their parent")
    func keptCarriesSampleRate() async throws {
        var caller = ServiceContext.topLevel
        caller[Marker.self] = "caller"
        let context = caller
        let tracer = WorldDatabaseTracer(base: InMemoryTracer())
        let sample = DatabaseSpanSample(rate: 10, kept: true)
        let span = await sample.run {
            #expect(WorldDatabaseTracing.isScoped)
            return tracer.startSpan(
                "MongoKitten.Insert<creature_world.world_events>", context: context)
        }
        #expect(span.attributes.get("SampleRate") == .int64(10))
        #expect(span.context[Marker.self] == "caller")
        span.end()
    }

    @Test("A dropped event's database spans start under an unsampled parent")
    func droppedLosesParent() async throws {
        var caller = ServiceContext.topLevel
        caller[Marker.self] = "caller"
        let context = caller
        let tracer = WorldDatabaseTracer(base: InMemoryTracer())
        let sample = DatabaseSpanSample(rate: 10, kept: false)
        let span = await sample.run {
            #expect(WorldDatabaseTracing.isScoped)
            return tracer.startSpan(
                "MongoKitten.Insert<creature_world.world_events>", context: context)
        }
        #expect(span.attributes.get("SampleRate") == nil)
        #expect(span.context[Marker.self] == nil)
        span.end()
    }

    @Test("Spans outside an event's database calls are untouched")
    func outsideUntouched() {
        let tracer = WorldDatabaseTracer(base: InMemoryTracer())
        #expect(!WorldDatabaseTracing.isScoped)
        let span = tracer.startSpan("world.event.process", context: .topLevel)
        #expect(span.attributes.get("SampleRate") == nil)
        span.end()
    }

    @Test("A rate of one keeps every event; ten keeps about one in ten")
    func drawRate() {
        #expect((0..<100).allSatisfy { _ in DatabaseSpanSample.draw(oneIn: 1).kept })
        #expect(DatabaseSpanSample.draw(oneIn: 0).rate == 1)
        let kept = (0..<10_000).filter { _ in DatabaseSpanSample.draw(oneIn: 10).kept }.count
        // Binomial mean 1,000, standard deviation 30: these bounds are 16 deviations out.
        #expect((500...1_500).contains(kept))
    }
}
