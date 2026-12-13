import Foundation

/// An app's Honeycomb ingest key: one synchronizable item in the shared Creature Keychain, so a
/// key set on one device reaches the others through iCloud Keychain, like the proxy API key.
///
/// Each product keeps its own item: the Information Bridge's key never reaches the Console, or
/// the other way round. The Console and Creature TV share one, so a key set on the Mac reaches
/// the Apple TV.
public struct TelemetryKey: Sendable, Equatable {
    let service: String
    static let account = "honeycomb-api-key"

    /// The Information Bridge's key, where the Bridge has always kept it.
    public static let informationBridge = TelemetryKey(
        service: "io.opsnlops.Information-Bridge.telemetry")

    /// The Console's key, shared with Creature TV.
    public static let console = TelemetryKey(service: "io.opsnlops.CreatureConsole.telemetry")

    /// The key, or nil when none was set. A Keychain that won't answer is an error, not an
    /// absence.
    public func value(bundle: Bundle = .main) throws -> String? {
        try item(bundle: bundle).value()
    }

    /// Stores the key, trimmed; an empty key removes it.
    public func set(_ key: String, bundle: Bundle = .main) throws {
        let item = try item(bundle: bundle)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try item.set(trimmed.isEmpty ? nil : trimmed)
        // Readable at launch after a reboot, before anyone unlocks the Mac (the Bridge runs
        // unattended).
        if !trimmed.isEmpty { try item.allowReadingWhileLocked() }
    }

    private func item(bundle: Bundle) throws -> CreatureKeychainItem {
        try CreatureKeychainItem(service: service, account: Self.account, bundle: bundle)
    }
}
