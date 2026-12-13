import CreatureAppSupport
import Foundation
public import Logging
// Internal: an app talks to `AppTelemetry`, never to the exporter's types.
internal import Observability

/// Telemetry for a GUI app: the Information Bridge, the Console, Creature TV. A GUI app never
/// sees the shell's `OTEL_EXPORTER_OTLP_*` environment, so it keeps its exporter in Settings:
/// the switch and endpoint in defaults, the Honeycomb key in the app's own `TelemetryKey`.
/// Plans: `docs/information-bridge-telemetry-plan.md`, `docs/console-telemetry-plan.md`.
///
/// Export is best effort. swift-otel batches in a bounded queue (2048 spans), retries a throttled
/// (429) or failing (5xx) export with backoff, and drops a batch that can't be sent - a laptop
/// with no network loses that batch and nothing else: the app never waits on Honeycomb. The
/// unified log stays the dependable record.
public struct AppTelemetry: Sendable {
    public enum Keys {
        public static let on = "telemetry.on"
        public static let endpoint = "telemetry.endpoint"
        /// This installation's `service.instance.id`, made once and kept.
        public static let instanceID = "telemetry.instanceID"
    }

    public static let defaultEndpoint = "https://api.honeycomb.io"

    /// The OpenTelemetry `service.name`, e.g. "creature-console".
    public let serviceName: String
    /// Where this app's Honeycomb key lives.
    public let key: TelemetryKey

    public init(serviceName: String, key: TelemetryKey) {
        self.serviceName = serviceName
        self.key = key
    }

    /// Once, at launch, before any swift-log `Logger` is made: logging to `localLog` (the unified
    /// log) always, and traces and logs to Honeycomb as well when Settings say so. The returned
    /// task runs the exporters for the life of the app; nil means nothing is exported. Changing
    /// Settings takes effect at the next launch.
    ///
    /// The key is only read when telemetry is on. A Keychain that won't answer counts as no key:
    /// the app still starts, with local logging.
    @discardableResult
    public func start(
        defaults: UserDefaults = .standard,
        localLog: @escaping @Sendable (String) -> any LogHandler
    ) -> Task<Void, Never>? {
        var keyError: (any Error)?
        var exporter: OTLPExporterSettings?
        if defaults.bool(forKey: Keys.on) {
            do {
                exporter = Self.exporter(defaults: defaults, apiKey: try key.value())
            } catch {
                keyError = error
            }
        }

        guard let exporter else {
            bootstrapLocalLogging(localLog)
            if let keyError {
                Logger(label: "telemetry").error(
                    "Telemetry is on, but the Honeycomb key couldn't be read",
                    metadata: ["error": "\(keyError)"])
            }
            return nil
        }

        do {
            let services = try bootstrapObservability(
                serviceName: serviceName, exporter: exporter,
                resourceAttributes: Self.resourceAttributes(defaults: defaults),
                localLog: localLog)
            let serviceName = serviceName
            return Task.detached {
                do {
                    try await runTelemetry(services)
                } catch {
                    Logger(label: "telemetry").error(
                        "Telemetry stopped",
                        metadata: ["service": "\(serviceName)", "error": "\(error)"])
                }
            }
        } catch {
            bootstrapLocalLogging(localLog)
            Logger(label: "telemetry").error(
                "Could not start telemetry", metadata: ["error": "\(error)"])
            return nil
        }
    }

    /// Local logging only, never export: a test run.
    public static func startLocalOnly(localLog: @escaping @Sendable (String) -> any LogHandler) {
        bootstrapLocalLogging(localLog)
    }

    /// The exporter Settings describe, or nil when telemetry is off or incomplete.
    static func exporter(on: Bool, endpoint: String?, apiKey: String?) -> OTLPExporterSettings? {
        guard on, let apiKey, !apiKey.isEmpty else { return nil }
        let text = (endpoint ?? defaultEndpoint).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text.isEmpty ? defaultEndpoint : text),
            url.scheme == "https" || url.scheme == "http", url.host() != nil
        else { return nil }
        return OTLPExporterSettings(endpoint: url, headers: ["x-honeycomb-team": apiKey])
    }

    /// The exporter `defaults` describe, with the key from the Keychain.
    static func exporter(defaults: UserDefaults, apiKey: String?) -> OTLPExporterSettings? {
        exporter(
            on: defaults.bool(forKey: Keys.on), endpoint: defaults.string(forKey: Keys.endpoint),
            apiKey: apiKey)
    }

    /// What every span and log from this app says about where it came from, so "which Console
    /// held the stream?" has an answer: the host, a stable id for this installation (hostnames
    /// can be generic on an iPhone or Apple TV), the app's version and the OS. swift-otel
    /// detects none of these itself.
    static func resourceAttributes(
        defaults: UserDefaults, bundle: Bundle = .main, process: ProcessInfo = .processInfo
    ) -> [String: String] {
        var instanceID = defaults.string(forKey: Keys.instanceID) ?? ""
        if UUID(uuidString: instanceID) == nil {
            instanceID = UUID().uuidString
            defaults.set(instanceID, forKey: Keys.instanceID)
        }
        var attributes = [
            "host.name": process.hostName,
            "service.instance.id": instanceID,
            "os.version": process.operatingSystemVersionString,
        ]
        if let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String
        {
            let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            attributes["service.version"] = build.map { "\(version) (\($0))" } ?? version
        }
        return attributes
    }
}
