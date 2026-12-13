import CreatureAppSupport
import CreatureAppTelemetry
import Foundation
import LoggingOSLog

/// Traces and logs from the Console and Creature TV to Honeycomb (#328), so "why did streaming
/// stop?" has an answer there: each live-control session is a `LiveControlSession` span, and
/// the server calls carry their `traceparent`. The switch, endpoint and key are in Network
/// Settings. The key is the Console's own (`TelemetryKey.console`), shared with Creature TV and
/// synced through iCloud Keychain like the proxy key, never the Information Bridge's.
enum ConsoleTelemetry {
    #if os(tvOS)
        static let serviceName = "creature-tv"
    #else
        static let serviceName = "creature-console"
    #endif

    /// The Console's Honeycomb key, which Creature TV shares.
    static let key = TelemetryKey.console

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
        AppTelemetry(serviceName: serviceName, key: key).start(localLog: LoggingOSLog.init)
    }
}
