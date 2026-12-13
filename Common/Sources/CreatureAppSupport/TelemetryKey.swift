import Foundation

/// The Creature apps' Honeycomb ingest key: one synchronizable item in the shared Creature
/// Keychain. A key set in the Information Bridge or the Console on one Mac reaches the family's
/// other apps there, and through iCloud Keychain the iPhone and the Apple TV.
public enum TelemetryKey {
    /// The Information Bridge kept the key first. Its item became the family's, so a key that
    /// is already set is never typed again.
    static let service = "io.opsnlops.Information-Bridge.telemetry"
    static let account = "honeycomb-api-key"

    /// The key, or nil when none was set. A Keychain that won't answer is an error, not an
    /// absence.
    public static func value(bundle: Bundle = .main) throws -> String? {
        try CreatureKeychainItem(service: service, account: account, bundle: bundle).value()
    }

    /// Stores the key, trimmed; an empty key removes it.
    public static func set(_ key: String, bundle: Bundle = .main) throws {
        let item = try CreatureKeychainItem(service: service, account: account, bundle: bundle)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try item.set(trimmed.isEmpty ? nil : trimmed)
        // Readable at launch after a reboot, before anyone unlocks the Mac (the Bridge runs
        // unattended).
        if !trimmed.isEmpty { try item.allowReadingWhileLocked() }
    }
}
