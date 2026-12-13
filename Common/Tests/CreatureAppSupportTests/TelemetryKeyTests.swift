import Testing

@testable import CreatureAppSupport

@Suite("Honeycomb keys")
struct TelemetryKeyTests {
    @Test("the Console and the Information Bridge never share a Keychain item")
    func productsKeepTheirOwnKeys() {
        #expect(TelemetryKey.console != TelemetryKey.informationBridge)
        #expect(TelemetryKey.console.service != TelemetryKey.informationBridge.service)
    }

    @Test("the Bridge's key stays where the Bridge has always kept it")
    func bridgeKeyUnmoved() {
        #expect(
            TelemetryKey.informationBridge.service == "io.opsnlops.Information-Bridge.telemetry")
        #expect(TelemetryKey.account == "honeycomb-api-key")
    }
}
