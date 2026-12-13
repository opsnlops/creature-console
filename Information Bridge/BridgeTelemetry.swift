import CreatureAppSupport
import CreatureAppTelemetry
import Foundation
import LoggingOSLog

/// Where the Bridge's traces and logs go: the family's `AppTelemetry`, as
/// "information-bridge". launchd starts the Bridge without the shell's environment, so the
/// exporter lives in Settings and the key in the shared Keychain (`TelemetryKey`).
/// Plan: `docs/information-bridge-telemetry-plan.md`.
enum BridgeTelemetry {
    typealias Keys = AppTelemetry.Keys

    static let telemetry = AppTelemetry(serviceName: "information-bridge")
    static var serviceName: String { telemetry.serviceName }
    static let defaultEndpoint = AppTelemetry.defaultEndpoint

    static func apiKey() throws -> String? { try TelemetryKey.value() }
    static func setAPIKey(_ key: String) throws { try TelemetryKey.set(key) }

    /// Once, at launch, before any `Logger` is made. Changing Settings takes effect at the next
    /// launch.
    @discardableResult
    static func start() -> Task<Void, Never>? {
        telemetry.start(localLog: LoggingOSLog.init)
    }
}
