import Common
import Foundation
import OSLog

enum Activity: CustomStringConvertible, Sendable {
    case idle
    case streaming
    case recording
    case preparingToRecord
    case connectingToServer
    case countingDownForFilming

    var description: String {
        switch self {
        case .idle:
            return "Idle"
        case .streaming:
            return "Streaming"
        case .recording:
            return "Recording"
        case .preparingToRecord:
            return "Preparing to Record"
        case .connectingToServer:
            return "Connecting to Server"
        case .countingDownForFilming:
            return "Countdown for Filming"
        }
    }

    /// A recording, its preparation, or a filming countdown: someone is at the Console and the
    /// joystick stream belongs to that capture, so it must never be cut for being idle (#326).
    var isCapturing: Bool {
        switch self {
        case .preparingToRecord, .recording, .countingDownForFilming:
            return true
        case .idle, .streaming, .connectingToServer:
            return false
        }
    }
}

/// The last live-control session the Console ended because nobody touched the joystick (#326).
/// Kept until that creature streams again, so whoever comes back to the Console can see why
/// streaming stopped long after the notice is gone.
struct IdleStopRecord: Equatable, Sendable {
    let creatureId: CreatureIdentifier
    let creatureName: String
    let stoppedAt: Date
    /// How long the joystick had been idle, in whole minutes.
    let idleMinutes: Int
}

/// A one-shot, non-blocking message for operational feedback that should remain visible without
/// interrupting the user's current task. The identifier lets the UI consume repeated messages
/// independently, even when their text is identical.
struct AppNotice: Identifiable, Equatable, Sendable {
    let id: UUID
    let message: String

    init(id: UUID = UUID(), message: String) {
        self.id = id
        self.message = message
    }
}

struct AppStateData: Sendable {
    let currentActivity: Activity
    let currentAnimation: Common.Animation?
    let selectedTrack: CreatureIdentifier?
    let showSystemAlert: Bool
    let systemAlertMessage: String
    let notice: AppNotice?
    var lastIdleStop: IdleStopRecord? = nil
}

actor AppState {
    static let shared = AppState()

    let logger = Logger(subsystem: "io.opsnlops.CreatureConsole", category: "AppState")

    private var currentActivity = Activity.idle
    private var currentAnimation: Common.Animation?
    private var selectedTrack: CreatureIdentifier?
    private var showSystemAlert: Bool = false
    private var systemAlertMessage: String = ""
    private var notice: AppNotice?
    private var lastIdleStop: IdleStopRecord?

    private var continuations: [UUID: AsyncStream<AppStateData>.Continuation] = [:]

    var stateUpdates: AsyncStream<AppStateData> {
        // Snapshot stream: only the latest state matters, so a slow subscriber skips
        // straight to the freshest value instead of replaying a backlog of stale ones.
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuations[id] = continuation

            let currentState = self.currentSnapshot()
            self.logger.debug(
                "AppState: New subscriber \(id) - seeding with activity: \(currentState.currentActivity.description)"
            )

            // Send current state immediately to new subscriber
            continuation.yield(currentState)

            continuation.onTermination = { @Sendable _ in
                Task { [id] in
                    await self.removeContinuation(id)
                }
            }
        }
    }

    /// Internal (not private) only so tests can use their own instance instead of racing on
    /// the singleton; the app always uses `shared`.
    init() {
        logger.info("AppState created")
    }

    private func currentSnapshot() -> AppStateData {
        AppStateData(
            currentActivity: self.currentActivity,
            currentAnimation: self.currentAnimation,
            selectedTrack: self.selectedTrack,
            showSystemAlert: self.showSystemAlert,
            systemAlertMessage: self.systemAlertMessage,
            notice: self.notice,
            lastIdleStop: self.lastIdleStop
        )
    }

    private func removeContinuation(_ id: UUID) {
        self.logger.debug("AppState: Removing subscriber \(id)")
        continuations.removeValue(forKey: id)
    }

    func getCurrentState() -> AppStateData {
        return currentSnapshot()
    }

    private func publishState() {
        let state = self.currentSnapshot()
        self.logger.debug(
            "AppState: Broadcasting state (activity: \(state.currentActivity.description), showAlert: \(state.showSystemAlert)) to \(self.continuations.count) subscribers"
        )
        for continuation in self.continuations.values {
            continuation.yield(state)
        }
    }

    func setCurrentActivity(_ activity: Activity) {
        self.logger.info("AppState: Setting activity to \(activity.description)")
        self.currentActivity = activity
        self.publishState()
    }

    /// Changes the activity only if it is still one of `expected`, in one step on this actor.
    /// Use it where the decision was made from an older reading, so a newer activity (a
    /// recording that started meanwhile, say) is never overwritten. Returns whether it changed.
    @discardableResult
    func transition(from expected: Set<Activity>, to activity: Activity) -> Bool {
        guard expected.contains(self.currentActivity) else {
            self.logger.info(
                "AppState: Not moving to \(activity.description): activity is now \(self.currentActivity.description)"
            )
            return false
        }
        setCurrentActivity(activity)
        return true
    }

    func recordIdleStop(_ record: IdleStopRecord) {
        self.lastIdleStop = record
        self.publishState()
    }

    /// Forgets the last idle stop if it was for `creatureId`, which is streaming again.
    func clearIdleStop(for creatureId: CreatureIdentifier) {
        guard self.lastIdleStop?.creatureId == creatureId else { return }
        self.lastIdleStop = nil
        self.publishState()
    }

    func setCurrentAnimation(_ animation: Common.Animation?) {
        self.currentAnimation = animation
        self.publishState()
    }

    func setSelectedTrack(_ track: CreatureIdentifier?) {
        self.selectedTrack = track
        self.publishState()
    }

    func setSystemAlert(show: Bool, message: String = "") {
        self.showSystemAlert = show
        self.systemAlertMessage = message
        self.publishState()
    }

    func postNotice(_ message: String) {
        self.notice = AppNotice(message: message)
        self.publishState()
    }

    func clearNotice(id: UUID) {
        guard self.notice?.id == id else { return }
        self.notice = nil
        self.publishState()
    }

    // Getters for actor access
    var getCurrentActivity: Activity { self.currentActivity }
    var getCurrentAnimation: Common.Animation? { self.currentAnimation }
    var getSelectedTrack: CreatureIdentifier? { self.selectedTrack }
    var getShowSystemAlert: Bool { self.showSystemAlert }
    var getSystemAlertMessage: String { self.systemAlertMessage }
    var getNotice: AppNotice? { self.notice }
    var getLastIdleStop: IdleStopRecord? { self.lastIdleStop }
}
