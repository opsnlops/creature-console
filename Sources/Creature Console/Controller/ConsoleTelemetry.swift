import CreatureAppTelemetry
import Foundation
import LoggingOSLog

/// Traces and logs from the Console and Creature TV to Honeycomb (#328), so "why did streaming
/// stop?" has an answer there: each live-control session is a `LiveControlSession` span, and
/// the server calls carry their `traceparent`. The switch and endpoint are in Network Settings;
/// the key is the family's `TelemetryKey`, synced through iCloud Keychain like the proxy key.
enum ConsoleTelemetry {
    #if os(tvOS)
        static let serviceName = "creature-tv"
    #else
        static let serviceName = "creature-console"
    #endif

    /// On unless turned off: with a key in the Keychain, a Console reports without setup.
    static var defaultPreferences: [String: Any] {
        [
            AppTelemetry.Keys.on: true,
            AppTelemetry.Keys.endpoint: AppTelemetry.defaultEndpoint,
        ]
    }

    /// Once, at launch, after the defaults are registered: the unified log always, Honeycomb
    /// as well when Settings say so. Under the test runner, the unified log only.
    static func start() {
        guard !TestRun.isActive else {
            AppTelemetry.startLocalOnly(localLog: LoggingOSLog.init)
            return
        }
        AppTelemetry(serviceName: serviceName).start(localLog: LoggingOSLog.init)
    }
}
