import Common
// Needed to configure swift-log (which the Common packages use)
import Logging
import LoggingOSLog
import OSLog
import SwiftData
import SwiftUI

@main
struct Creature_TVApp: App {

    let appState = AppState.shared
    let eventLoop = EventLoop.shared
    let audioManager = AudioManager.shared
    let messageProcessor = SwiftMessageProcessor.shared
    let joystickManager = JoystickManager.shared
    let statusLights = StatusLightsManager.shared
    let healthCache = CreatureHealthCache.shared

    let modelContainer: ModelContainer

    init() {
        let logger = Logger(subsystem: "io.opsnlops.CreatureConsole", category: "CreatureConsole")


        /**
         Set up default prefs for static things
         */
        let defaultPreferences: [String: Any] = [
            "serverAddress": "server.prod.chirpchirp.dev",
            "serverPort": 443,
            "serverUseTLS": true,
            "serverLogsScrollBackLines": 150,
            "eventLoopMillisecondsPerFrame": 20,
            "logSpareTime": true,
            "logSpareTimeFrameInterval": 1000,
            "useOurJoystick": true,
            "activeUniverse": 1,
            "relayHost": "10.69.66.1",
            "sacnRelayPort": 1963,
            "audioRelayPort": 1964,
            "spatialHeadTrackingEnabled": true,
        ]
        UserDefaults.standard.register(defaults: defaultPreferences)
        UserDefaults.standard.register(defaults: ConsoleTelemetry.defaultPreferences)

        // Configure swift-log for the Common package, before any swift-log Logger: the unified
        // log always, Honeycomb as well when Network Settings say so (#328).
        ConsoleTelemetry.start()
        PreferenceMigration.migrateRelayKeys()

        // Initialize async components
        Task {
            // Make sure the appState is good
            await AppState.shared.setCurrentActivity(.idle)

            // Init the joystick
            await registerJoystickHandlers()
        }

        // Connect to the server
        do {
            try CreatureServerClient.shared.connect(
                serverHostname: UserDefaults.standard.string(forKey: "serverAddress")
                    ?? "127.0.0.1",
                serverPort: UserDefaults.standard.integer(forKey: "serverPort"),
                useTLS: UserDefaults.standard.bool(forKey: "serverUseTLS")
            )

            logger.info("connected to server")
            Task {
                await AppState.shared.setCurrentActivity(.idle)
            }

        } catch {
            logger.critical("Error opening server connection: \(error)")
        }

        // Set up SwiftData model container (local file-backed; no CloudKit)
        do {
            let fm = FileManager.default
            #if os(tvOS)
                let baseDirectory: FileManager.SearchPathDirectory = .cachesDirectory
                let dataDirectory = try fm.url(
                    for: baseDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let storeURL = dataDirectory.appendingPathComponent("CreatureConsoleTVStore.sqlite")
            #else
                let baseDirectory: FileManager.SearchPathDirectory = .applicationSupportDirectory
                let dataDirectory = try fm.url(
                    for: baseDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let storeURL = dataDirectory.appendingPathComponent(
                    "CreatureConsoleTVStore", isDirectory: true)
                try fm.createDirectory(at: storeURL, withIntermediateDirectories: true)
            #endif

            let container = try Self.makeModelContainer(at: storeURL)
            self.modelContainer = container

            // Set the container in the shared data store
            Task {
                await SwiftDataStore.shared.setContainer(container)
            }
        } catch {
            fatalError("Failed to create SwiftData ModelContainer: \(error)")
        }

    }

    /// All persisted SwiftData models — `AppSchema` is the single source of truth shared with
    /// the main app. (An earlier inline copy of this list silently drifted and left the TV
    /// without `StageModel`, which blanked every stage-dependent screen. Never fork it again.)
    private static var modelTypes: [any PersistentModel.Type] {
        AppSchema.modelTypes
    }

    /// Open the model container, recovering from an un-migratable schema change by wiping the
    /// (disposable, server-backed) cache store and recreating it.
    ///
    /// Wipes up front when the model-set fingerprint changed (catches *removed* models, which
    /// SwiftData opens into a corrupt store without throwing — see `SwiftDataStoreMigration`),
    /// with the catch as a last resort for changes that do throw.
    private static func makeModelContainer(at storeURL: URL) throws -> ModelContainer {
        let schema = Schema(modelTypes)
        let config = ModelConfiguration(url: storeURL)

        if SwiftDataStoreMigration.needsWipe(storeURL: storeURL, modelTypes: modelTypes) {
            wipeStore(at: storeURL)
        }

        do {
            let container = try ModelContainer(for: schema, configurations: config)
            SwiftDataStoreMigration.recordSignature(storeURL: storeURL, modelTypes: modelTypes)
            return container
        } catch {
            wipeStore(at: storeURL)
            let container = try ModelContainer(for: schema, configurations: config)
            SwiftDataStoreMigration.recordSignature(storeURL: storeURL, modelTypes: modelTypes)
            return container
        }
    }

    private static func wipeStore(at storeURL: URL) {
        let fm = FileManager.default
        let base = storeURL.lastPathComponent
        let parent = storeURL.deletingLastPathComponent()
        for name in [base, base + "-shm", base + "-wal"] {
            try? fm.removeItem(at: parent.appendingPathComponent(name))
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(ConsoleStore.shared)
        }
        .modelContainer(modelContainer)
    }
}
