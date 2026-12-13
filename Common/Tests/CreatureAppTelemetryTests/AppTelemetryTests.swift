import Foundation
import Testing

@testable import CreatureAppTelemetry

@Suite("A GUI app's telemetry settings")
struct AppTelemetryTests {
    /// A defaults domain of the test's own, removed afterwards.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "AppTelemetryTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test("Off, or with no key, exports nothing")
    func offOrKeyless() {
        #expect(AppTelemetry.exporter(on: false, endpoint: nil, apiKey: "key") == nil)
        #expect(AppTelemetry.exporter(on: true, endpoint: nil, apiKey: nil) == nil)
        #expect(AppTelemetry.exporter(on: true, endpoint: nil, apiKey: "") == nil)
    }

    @Test("On with a key sends to Honeycomb with the key as the team header")
    func onWithKey() throws {
        let exporter = try #require(
            AppTelemetry.exporter(on: true, endpoint: nil, apiKey: "hcaik_test"))
        #expect(exporter.endpoint.absoluteString == AppTelemetry.defaultEndpoint)
        #expect(exporter.headers == ["x-honeycomb-team": "hcaik_test"])
    }

    @Test("A blank endpoint falls back to Honeycomb; a non-HTTP one exports nothing")
    func endpoints() throws {
        let blank = try #require(
            AppTelemetry.exporter(on: true, endpoint: "  ", apiKey: "key"))
        #expect(blank.endpoint.absoluteString == AppTelemetry.defaultEndpoint)
        let collector = try #require(
            AppTelemetry.exporter(on: true, endpoint: "http://collector.local:4318", apiKey: "key"))
        #expect(collector.endpoint.absoluteString == "http://collector.local:4318")
        #expect(AppTelemetry.exporter(on: true, endpoint: "ftp://nope", apiKey: "key") == nil)
        #expect(AppTelemetry.exporter(on: true, endpoint: "not a url", apiKey: "key") == nil)
    }

    @Test("Settings come from defaults")
    func fromDefaults() throws {
        try withDefaults { defaults in
            #expect(AppTelemetry.exporter(defaults: defaults, apiKey: "key") == nil)
            defaults.set(true, forKey: AppTelemetry.Keys.on)
            defaults.set("https://api.eu1.honeycomb.io", forKey: AppTelemetry.Keys.endpoint)
            let exporter = try #require(AppTelemetry.exporter(defaults: defaults, apiKey: "key"))
            #expect(exporter.endpoint.absoluteString == "https://api.eu1.honeycomb.io")
        }
    }

    @Test("Each installation keeps one instance id, made the first time")
    func stableInstanceID() throws {
        try withDefaults { defaults in
            let first = AppTelemetry.resourceAttributes(defaults: defaults)
            let second = AppTelemetry.resourceAttributes(defaults: defaults)
            let id = try #require(first["service.instance.id"])
            #expect(UUID(uuidString: id) != nil)
            #expect(second["service.instance.id"] == id)
            #expect(first["host.name"]?.isEmpty == false)
            #expect(first["os.version"]?.isEmpty == false)
        }
    }

    @Test("A damaged instance id is replaced, not sent")
    func damagedInstanceID() throws {
        try withDefaults { defaults in
            defaults.set("not-a-uuid", forKey: AppTelemetry.Keys.instanceID)
            let id = try #require(
                AppTelemetry.resourceAttributes(defaults: defaults)["service.instance.id"])
            #expect(UUID(uuidString: id) != nil)
            #expect(defaults.string(forKey: AppTelemetry.Keys.instanceID) == id)
        }
    }
}
