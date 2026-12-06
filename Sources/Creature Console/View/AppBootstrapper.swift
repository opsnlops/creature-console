import Common
import CreatureAppSupport
import OSLog
import SwiftData
import SwiftUI

actor AppBootstrapper {
    static let shared = AppBootstrapper()
    /// Keeps the launch import to one run, and keeps a foreground refresh from running until
    /// it has finished. The scene goes `.active` just after launch, so without this the
    /// refresh fetched every list a second time (#319).
    private var gate = CacheSyncGate()
    private let logger = Logger(
        subsystem: "io.opsnlops.CreatureConsole", category: "AppBootstrapper")

    public func startIfNeeded() async {
        guard gate.beginLaunch() else { return }

        // Under the test runner the host app must stay quiet: the websocket pipeline would
        // stream server logs into the real SwiftData store while suites create containers
        // in parallel, corrupting CoreData's model cache (issue #38). The launch is never
        // marked finished here, so foreground refreshes stay quiet too.
        guard !TestRun.isActive else {
            logger.info("test run detected — skipping app bootstrap")
            return
        }

        await AppState.shared.setCurrentActivity(.connectingToServer)

        // Connect websocket immediately so health data starts flowing
        await CreatureServerClient.shared.connectWebsocket(processor: SwiftMessageProcessor.shared)

        let imports = await importCachesSequentially()

        let errors = logImportResults(imports)
        if !errors.isEmpty {
            let message =
                "Some data failed to load from server:\n"
                + errors.map { "• \($0)" }.joined(separator: "\n")
                + "\n\nThe app will use cached data if available."
            // Bootstrap runs while the root sheet hierarchy is still settling. Keep import
            // failures visible without presenting an AppKit alert during launch.
            await AppState.shared.postNotice(message)
        }

        gate.finishLaunch()

        // Now that caches are populated, set to idle
        await AppState.shared.setCurrentActivity(.idle)
    }

    /// Re-imports every cache when a scene comes back to the foreground. Skipped while the
    /// launch import is still running (it is already fetching fresh data) and while another
    /// refresh is running.
    public func refreshCachesAfterWake() async {
        guard gate.beginRefresh() else {
            logger.debug("Skipping wake refresh: launch import or another refresh is running")
            return
        }
        defer { gate.finishRefresh() }

        logger.debug("Refreshing caches after wake")

        let imports = await importCachesSequentially()

        let errors = logImportResults(imports)
        if !errors.isEmpty {
            let message =
                "Some data failed to refresh:\n" + errors.map { "• \($0)" }.joined(separator: "\n")
            await AppState.shared.postNotice(message)
        }
    }

    /// SwiftData imports all share the application's container. Keeping them ordered avoids
    /// concurrent model-cache/context work, which has caused intermittent Core Data crashes.
    private func importCachesSequentially() async -> [(
        label: String, result: Result<String, any Error>
    )] {
        [
            (
                "Creature cache",
                (await CreatureManager.shared.populateCache()).mapError { $0 as Error }
            ),
            ("Animation metadata", await importAnimationsIntoSwiftData()),
            ("Playlists", await importPlaylistsIntoSwiftData()),
            ("Sounds", await importSoundsIntoSwiftData()),
            ("Fixtures", await importFixturesIntoSwiftData()),
            ("Dialog scripts", await importDialogScriptsIntoSwiftData()),
            ("Storyboards", await importStoryboardsIntoSwiftData()),
            ("Stages", await importStagesIntoSwiftData()),
            ("Music library", await importMusicPiecesIntoSwiftData()),
        ]
    }

    private func importStagesIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = StageImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.listStages()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) stages")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importSoundsIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = SoundImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.listSounds()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) sounds")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importAnimationsIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = AnimationMetadataImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.listAnimations()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) animations")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importPlaylistsIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = PlaylistImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.getAllPlaylists()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) playlists")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importFixturesIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = DmxFixtureImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.getAllFixtures()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) fixtures")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importMusicPiecesIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = MusicPieceImporter(modelContainer: container)
            switch await CreatureServerClient.shared.listMusicPieces() {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) music pieces")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importDialogScriptsIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = DialogScriptImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.listDialogScripts()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) dialog scripts")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    private func importStoryboardsIntoSwiftData() async -> Result<String, Error> {
        do {
            let container = await SwiftDataStore.shared.container()
            let importer = StoryboardImporter(modelContainer: container)
            let server = CreatureServerClient.shared
            let result = await server.listStoryboards()
            switch result {
            case .success(let list):
                try await importer.upsertBatch(list)
                return .success("Imported \(list.count) storyboards")
            case .failure(let serverError):
                return .failure(serverError)
            }
        } catch {
            return .failure(error)
        }
    }

    /// Logs each labeled import result and returns the human-readable messages for any that
    /// failed (empty when everything succeeded). Callers decide how to surface the failures.
    private func logImportResults(
        _ imports: [(label: String, result: Result<String, any Error>)]
    ) -> [String] {
        var errors: [String] = []
        for entry in imports {
            switch entry.result {
            case .success(let message):
                logger.debug("\(entry.label): \(message)")
            case .failure(let error):
                logger.warning(
                    "Failed to import \(entry.label): \(error.localizedDescription)")
                errors.append("\(entry.label): \(error.localizedDescription)")
            }
        }
        return errors
    }
}
