import Common
import Foundation
import GameController
import OSLog

enum SelectedJoystick: Sendable, Equatable {
    case sixAxis
    case acw
    case none

    /// The `joystick.kind` a live-control session span carries (#328).
    var telemetryName: String {
        switch self {
        case .sixAxis: "six_axis"
        case .acw: "acw"
        case .none: "none"
        }
    }

    func getBButtonSymbol() -> String {
        switch self {
        case .sixAxis:
            return "b.circle"
        case .acw:
            return "b.square"
        case .none:
            return "questionmark.circle"
        }
    }
}

struct JoystickManagerState: Sendable {
    let aButtonPressed: Bool
    let bButtonPressed: Bool
    let xButtonPressed: Bool
    let yButtonPressed: Bool
    let selectedJoystick: SelectedJoystick
    let values: [UInt8]
    let connected: Bool
    let manufacturer: String?
    let serialNumber: String?
    let versionNumber: Int?

    /// A resting, disconnected state — the value to seed UI with before the first update.
    static let initial = JoystickManagerState(
        aButtonPressed: false,
        bButtonPressed: false,
        xButtonPressed: false,
        yButtonPressed: false,
        selectedJoystick: .sixAxis,
        values: [],
        connected: false,
        manufacturer: nil,
        serialNumber: nil,
        versionNumber: nil
    )
}

/// One event-loop tick's worth of joystick input for `CreatureManager`, read in a single hop.
struct JoystickControlSample: Sendable {
    /// The active joystick's axes: what a stream frame or a recording carries.
    let values: [UInt8]
    /// Everything that counts as someone being there for the idle stop (#326): the active
    /// joystick, plus the DualSense when April's own joystick is the active one, because the
    /// idle-stop warning buzzes the DualSense and nudging it must keep the stream.
    let idleAxes: [UInt8]
    let idleButtons: [Bool]
}

/// A singleton that reflects the current state of the joystick.
///
/// The hardware joysticks themselves are `@MainActor` (IOKit and GameController both deliver
/// on the main run loop), but input is event-driven: the OS pushes changes into each
/// joystick's lock-protected `mirror`, and this actor samples the mirror once per event-loop
/// tick — no main-actor hop, so the control cadence can't be starved by UI work (issue #56) —
/// and fans changes out to subscribers off the main thread.
actor JoystickManager {
    static let shared = JoystickManager()

    let logger = Logger(subsystem: "io.opsnlops.CreatureConsole", category: "JoystickManager")

    /// Current state of all joystick inputs, mirrored from the active joystick each poll
    var aButtonPressed = false
    var bButtonPressed = false
    var xButtonPressed = false
    var yButtonPressed = false
    var values: [UInt8] = Array(repeating: 0, count: 8)

    var connected: Bool = false
    var serialNumber: String?
    var versionNumber: Int?
    var manufacturer: String?
    private var selectedJoystick: SelectedJoystick = .sixAxis

    private var continuations: [UUID: AsyncStream<JoystickManagerState>.Continuation] = [:]

    /// The idle-stop warning on the DualSense (#326), while it runs.
    private var idleStopWarningTask: Task<Void, Never>?

    var stateUpdates: AsyncStream<JoystickManagerState> {
        AsyncStream { continuation in
            let id = UUID()
            Task { [weak self] in
                await self?.addContinuation(id: id, continuation)
            }
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id) }
            }
        }
    }


    // Behold, the two genders. Immutable references to @MainActor objects, so both the actor
    // and main-actor sides of this type can reach them.
    let sixAxisJoystick: SixAxisJoystick
    #if os(macOS)
        let acwJoystick: AprilsCreatureWorkshopJoystick
    #endif


    private init() {
        self.sixAxisJoystick = SixAxisJoystick()
        #if os(macOS)
            self.acwJoystick = AprilsCreatureWorkshopJoystick(vendorID: 0x2e8a, productID: 0x1003)
        #endif

        // Subscribe to AppState changes to update joystick light automatically
        Task {
            logger.debug("Starting AppState subscription for joystick light updates")

            // Set initial light based on current AppState
            await self.updateJoystickLightFromCurrentAppState()

            // Repaint on activity changes only (a notice or alert alone changes nothing), and
            // leave the DualSense alone while it flashes the idle-stop warning: the warning
            // hands the light back when it ends.
            var lastActivity: Activity?
            for await appState in await AppState.shared.stateUpdates {
                guard appState.currentActivity != lastActivity else { continue }
                lastActivity = appState.currentActivity
                if await self.idleStopWarningTask == nil {
                    await self.updateJoystickLight(activity: appState.currentActivity)
                }
            }
            logger.warning("JoystickManager: AppState AsyncStream ended unexpectedly")
        }
    }

    /// Return whatever joystick we should use for an operation.
    ///
    /// On macOS this could be our own hardware or the system one; on iOS/tvOS IOKit doesn't
    /// exist, so it's always the system joystick.
    @MainActor
    private var activeJoystick: (joystick: Joystick, selected: SelectedJoystick) {
        #if os(macOS)
            if acwJoystick.connected
                && UserDefaults.standard.bool(forKey: "useOurJoystick")
            {
                return (acwJoystick, .acw)
            }
        #endif
        return (sixAxisJoystick, .sixAxis)
    }

    /// Sample the active joystick's state mirror. The OS pushes hardware events into the
    /// mirrors as they happen (IOKit callbacks, GameController value-changed handlers), so
    /// this is a lock-protected read — **no main-actor hop** — and the event loop's cadence
    /// stays independent of main-thread health (issue #56). `UserDefaults` is thread-safe.
    private func sampleActiveJoystick() -> (state: JoystickState, selected: SelectedJoystick) {
        #if os(macOS)
            let acwState = acwJoystick.mirror.current
            if acwState.connected && UserDefaults.standard.bool(forKey: "useOurJoystick") {
                return (acwState, .acw)
            }
        #endif
        return (sixAxisJoystick.mirror.current, .sixAxis)
    }

    /// Called from the EventLoop when it's time to sample the joystick and mirror any
    /// changed values. Only publishes when something actually changed, which limits UI updates
    /// to the event-loop rate.
    func poll() {
        let (snapshot, selected) = sampleActiveJoystick()

        var stateChanged = false

        if selected != self.selectedJoystick {
            self.selectedJoystick = selected
            stateChanged = true
        }

        if snapshot.aButtonPressed != self.aButtonPressed {
            self.aButtonPressed = snapshot.aButtonPressed
            stateChanged = true
        }

        if snapshot.bButtonPressed != self.bButtonPressed {
            self.bButtonPressed = snapshot.bButtonPressed
            stateChanged = true
        }

        if snapshot.xButtonPressed != self.xButtonPressed {
            self.xButtonPressed = snapshot.xButtonPressed
            stateChanged = true
        }

        if snapshot.yButtonPressed != self.yButtonPressed {
            self.yButtonPressed = snapshot.yButtonPressed
            stateChanged = true
        }

        if snapshot.values != self.values {
            self.values = snapshot.values
            stateChanged = true
        }

        // Connection state and device metadata are part of the published state too — a
        // subscriber (like the debug view) needs to see connects and disconnects.
        if snapshot.connected != self.connected {
            self.connected = snapshot.connected
            stateChanged = true
        }

        if snapshot.serialNumber != self.serialNumber
            || snapshot.versionNumber != self.versionNumber
            || snapshot.manufacturer != self.manufacturer
        {
            self.serialNumber = snapshot.serialNumber
            self.versionNumber = snapshot.versionNumber
            self.manufacturer = snapshot.manufacturer
            stateChanged = true
        }

        if stateChanged {
            publishState()
        }
    }

    /// What the last poll saw, for the event loop: see `JoystickControlSample`. Mirrors are
    /// lock-protected reads, so this never waits on the main actor (issue #56).
    func controlSample() -> JoystickControlSample {
        var idleAxes = values
        var idleButtons = [aButtonPressed, bButtonPressed, xButtonPressed, yButtonPressed]
        if selectedJoystick == .acw {
            let dualSense = sixAxisJoystick.mirror.current
            idleAxes += dualSense.values
            idleButtons += [
                dualSense.aButtonPressed, dualSense.bButtonPressed,
                dualSense.xButtonPressed, dualSense.yButtonPressed,
            ]
        }
        return JoystickControlSample(values: values, idleAxes: idleAxes, idleButtons: idleButtons)
    }

    var isConnected: Bool { connected }
    /// The joystick that drives a stream right now.
    var selectedJoystickKind: SelectedJoystick { selectedJoystick }
    var getManufacturer: String? { manufacturer }
    var getSerialNumber: String? { serialNumber }
    var getVersionNumber: Int? { versionNumber }

    private func currentSnapshot() -> JoystickManagerState {
        JoystickManagerState(
            aButtonPressed: aButtonPressed,
            bButtonPressed: bButtonPressed,
            xButtonPressed: xButtonPressed,
            yButtonPressed: yButtonPressed,
            selectedJoystick: selectedJoystick,
            values: values,
            connected: connected,
            manufacturer: manufacturer,
            serialNumber: serialNumber,
            versionNumber: versionNumber
        )
    }

    private func addContinuation(
        id: UUID, _ continuation: AsyncStream<JoystickManagerState>.Continuation
    ) {
        continuations[id] = continuation
        // Seed with the current state immediately
        continuation.yield(currentSnapshot())
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func publishState() {
        let snapshot = currentSnapshot()
        for continuation in continuations.values {
            continuation.yield(snapshot)
        }
    }

    @MainActor
    func updateJoystickLight(activity: Activity) {
        activeJoystick.joystick.updateJoystickLight(activity: activity)
    }

    func updateJoystickLightFromCurrentAppState() async {
        let currentActivity = await AppState.shared.getCurrentActivity
        await updateJoystickLight(activity: currentActivity)
    }

    @MainActor
    func getBButtonSymbol() -> String {
        activeJoystick.joystick.getBButtonSymbol()
    }

    @MainActor
    func getAButtonSymbol() -> String {
        activeJoystick.joystick.getAButtonSymbol()
    }

    @MainActor
    func getXButtonSymbol() -> String {
        activeJoystick.joystick.getXButtonSymbol()
    }

    @MainActor
    func getYButtonSymbol() -> String {
        activeJoystick.joystick.getYButtonSymbol()
    }

    /// Re-scan the connected GameController devices and adopt the first extended gamepad.
    /// Called on connect/disconnect notifications; scanning here (instead of passing the
    /// controller in) keeps the non-Sendable `GCController` from ever crossing isolation.
    @MainActor
    func refreshSixAxisController() {
        let controller = GCController.controllers().first(where: { $0.extendedGamepad != nil })
        sixAxisJoystick.controller = controller

        // Update light when controller connects based on current AppState
        if controller != nil {
            Task {
                await self.updateJoystickLightFromCurrentAppState()
            }
        }
    }

    @MainActor
    func configureACWJoystick() {
        #if os(macOS)
            acwJoystick.setMatchingCriteria()
            acwJoystick.registerCallbacks()
            acwJoystick.openManager()
            acwJoystick.scheduleWithRunLoop()
        #endif
    }

    func playRecordingCountdownHaptics() async {
        await sixAxisJoystick.playRecordingCountdownHaptics()
    }

    func cancelRecordingCountdownHaptics() async {
        await sixAxisJoystick.cancelRecordingCountdownHaptics()
    }

    /// Flashes and buzzes the DualSense before an idle stream is stopped (#326), for at most
    /// `duration`; `cancelIdleStopWarning()` normally ends it first. Returns whether a DualSense
    /// is there to show it (the on-screen notice is shown either way).
    @discardableResult
    func startIdleStopWarning(lasting duration: Duration) async -> Bool {
        await cancelIdleStopWarning()
        let joystick = sixAxisJoystick
        idleStopWarningTask = Task {
            await joystick.runIdleStopWarning(lasting: duration)
            guard !Task.isCancelled else { return }
            // Nobody ended it, which the owner always should before this. Tidy up anyway.
            logger.warning(
                "Idle-stop warning ran its full \(duration) without being ended; restoring the light"
            )
            idleStopWarningTask = nil
            await restoreDualSenseLight()
        }
        return await joystick.canShowIdleStopWarning
    }

    /// Ends the idle-stop warning, waits until it has stopped touching the controller, then
    /// gives the DualSense's light back to the current activity.
    func cancelIdleStopWarning() async {
        guard let task = idleStopWarningTask else { return }
        idleStopWarningTask = nil
        task.cancel()
        await task.value
        await restoreDualSenseLight()
    }

    /// The warning drives the DualSense whichever joystick is active, so restore that one.
    private func restoreDualSenseLight() async {
        let activity = await AppState.shared.getCurrentActivity
        await sixAxisJoystick.updateJoystickLight(activity: activity)
    }
}


extension JoystickManager {
    static func mock() -> JoystickManager {
        let mockJoystickManager = JoystickManager()
        // Note: Mock joystick configuration removed for Swift 6 actor compliance
        // If needed, configure joysticks through actor methods after creation
        return mockJoystickManager
    }
}
