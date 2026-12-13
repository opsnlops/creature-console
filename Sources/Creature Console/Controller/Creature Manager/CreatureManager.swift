import Common
import CreatureAppSupport
import Foundation
import OSLog
import SwiftData
import SwiftUI

/// The `CreatureManager` is what owns talking to all of the creatures. This allows me to keep SwiftUI things out of the [CreatureServerClient]
actor CreatureManager {

    internal var server = CreatureServerClient.shared

    // Allllll by my seeelllllffffff
    static let shared = CreatureManager()

    let logger = Logger(subsystem: "io.opsnlops.CreatureConsole", category: "CreatureManager")

    private var activeUniverse: UniverseIdentifier {
        UniverseIdentifier(UserDefaults.standard.integer(forKey: "activeUniverse"))
    }

    private var streamingCreature: CreatureIdentifier?
    /// Universe override for the current streaming session (e.g. from a storyboard tile).
    /// `nil` follows the active universe.
    private var streamingUniverse: UniverseIdentifier?
    /// The streamed creature's name, looked up off the event loop when the stream starts.
    private var streamingCreatureName: String?
    private var streamStartedAt: ContinuousClock.Instant?
    /// Bumped by every stream start and stop, so work that awaited can tell whether the stream
    /// it was deciding about is still the one running.
    private var streamGeneration = 0
    private var isRecording: Bool = false

    /// The activity as `AppState` last published it, kept by a subscription so the 50 Hz tick
    /// never waits on `AppState` to read it. Decisions that change the activity still go
    /// through `AppState.transition(from:to:)`, which checks the real value.
    private var currentActivity: Activity = .idle

    /// Consecutive stream-frame send failures. Frames go out at 50Hz, so a dead connection
    /// would log 50 warnings a second — log the first failure, then every 250th (~5s), and
    /// the recovery.
    private var streamFailureCount = 0
    private let streamFailureLogInterval = 250

    /// Ends a live stream nobody is driving (#326). A forgotten stream otherwise holds its
    /// creature forever: the server refuses to schedule anything on a streamed creature.
    private var idleDetector = JoystickIdleDetector(now: .now)

    /// Whether the controller is flashing and buzzing the idle-stop warning, and for which
    /// stream it started.
    private var idleWarningActive = false
    private var idleWarningGeneration = 0

    /// The running stream as a span in Honeycomb (#328), from `beginStream` to `clearStream`.
    private var liveSession: LiveControlSession?

    // Create a buffer to use for recording
    public private(set) var motionDataBuffer: [Data] = []

    private init() {
        Task { await self.followAppState() }
    }

    /// What `toggleStreaming(to:universe:)` did.
    enum LiveControlToggle: Sendable, Equatable {
        case started(CreatureIdentifier)
        case stopped
        /// Starting was refused; the message says why.
        case refused(String)
    }

    /// Start streaming for a recording (Record Track). Live control from the detail screen and
    /// storyboards goes through `toggleStreaming(to:universe:)` instead.
    func startStreamingToCreature(creatureId: CreatureIdentifier) async -> Result<
        String, ServerError
    > {
        beginStream(creatureId, universe: nil, source: "recording")
        return .success("Started streaming to \(creatureId)")
    }

    /// Stop streaming without touching the activity: the caller (a recording ending) owns it.
    func stopStreaming(reason: String = "stopped by the app") async -> Result<String, ServerError> {
        clearStream(.recordingEnd, detail: reason)
        await endIdleWarning(averted: nil)
        return .success("Stopped streaming")
    }

    /// The creature currently under live (joystick) control, if any.
    func currentStreamingCreature() -> CreatureIdentifier? { streamingCreature }

    /// Single source of truth for toggling live control, used by the creature detail screens
    /// (Console and TV) and storyboards. Per-creature semantics: if `creatureId` is already the
    /// streamed creature, stop (→ `.idle`); otherwise start or switch to it (→ `.streaming`).
    /// Starting is refused while a recording or filming countdown owns the joystick. The 50 Hz
    /// `EventLoop` picks up the new stream on the next tick.
    @discardableResult
    func toggleStreaming(to creatureId: CreatureIdentifier, universe: UniverseIdentifier? = nil)
        async -> LiveControlToggle
    {
        if streamingCreature == creatureId {
            await endLiveControl(.manual, detail: "stopped by the operator")
            return .stopped
        }
        guard !currentActivity.isCapturing else {
            let message =
                "Can't start live control during \(currentActivity.description.lowercased())."
            logger.notice("\(message, privacy: .public)")
            return .refused(message)
        }
        beginStream(creatureId, universe: universe, source: "live control")
        await AppState.shared.setCurrentActivity(.streaming)
        return .started(creatureId)
    }

    // MARK: - Stream lifecycle

    /// The one place a stream starts. Synchronous, so no tick can see half of it.
    private func beginStream(
        _ creatureId: CreatureIdentifier, universe: UniverseIdentifier?, source: String
    ) {
        if let current = streamingCreature {
            clearStream(
                current == creatureId ? .superseded : .creatureSwitch,
                detail: "switched to \(creatureId) for \(source)")
        }
        streamingCreature = creatureId
        streamingUniverse = universe
        streamingCreatureName = nil
        streamStartedAt = .now
        streamGeneration += 1
        idleDetector.reset(at: .now)
        liveSession = LiveControlSession(
            creatureID: creatureId, universe: universe ?? activeUniverse)
        logger.notice(
            "Live control started: \(creatureId, privacy: .public) on universe \(universe.map(String.init) ?? "active", privacy: .public), for \(source, privacy: .public)"
        )

        let generation = streamGeneration
        Task {
            await self.noteJoystickKind(
                await JoystickManager.shared.selectedJoystickKind, generation: generation)
            await self.resolveStreamingCreatureName(creatureId, generation: generation)
            await AppState.shared.clearIdleStop(for: creatureId)
        }
    }

    /// The one place a stream ends. Synchronous, so no frame goes out after it returns.
    /// `reason` is the session span's `streaming.end_reason`; `detail` is for the log.
    private func clearStream(_ reason: LiveControlEndReason, detail: String) {
        guard let creatureId = streamingCreature else { return }
        let now = ContinuousClock.now
        let ranSeconds = streamStartedAt.map { wholeSeconds($0.duration(to: now)) } ?? 0
        logger.notice(
            "Live control ended: \(self.displayName(creatureId), privacy: .public) (\(creatureId, privacy: .public)) after \(ranSeconds)s; \(reason.rawValue, privacy: .public): \(detail, privacy: .public)"
        )
        liveSession?.end(
            reason: reason,
            idleTimeout: StreamingIdleStop.timeout(
                minutes: StreamingIdleStop.storedMinutes(in: .standard)),
            idleFor: idleDetector.idleDuration(at: now), now: now)
        liveSession = nil
        streamingCreature = nil
        streamingUniverse = nil
        streamingCreatureName = nil
        streamStartedAt = nil
        streamGeneration += 1
    }

    /// Stops live control through the normal path: clear the stream, then let `AppState` tell
    /// every subscriber (UI, joystick lights) that we're idle. Only a live-control session
    /// becomes idle: if a recording or filming countdown took over meanwhile, it keeps its
    /// activity, and a stream left running under some other activity is simply ended.
    private func endLiveControl(_ reason: LiveControlEndReason, detail: String) async {
        clearStream(reason, detail: detail)
        await AppState.shared.transition(from: [.streaming], to: .idle)
        await endIdleWarning(averted: nil)
    }

    /// Keeps `currentActivity`. A recording or filming countdown means someone is here, so
    /// any idle-stop warning ends and the idle clock restarts.
    private func followAppState() async {
        for await state in await AppState.shared.stateUpdates {
            let activity = state.currentActivity
            guard activity != currentActivity else { continue }
            currentActivity = activity
            if activity.isCapturing {
                idleDetector.reset(at: .now)
                await endIdleWarning(averted: "\(activity.description.lowercased()) started")
            }
        }
        logger.warning("CreatureManager: AppState stream ended unexpectedly")
    }

    // MARK: - Event loop

    /// This is called from the event look when it's our time to grab a frame
    func onEventLoopTick() async {
        guard streamingCreature != nil || isRecording else { return }

        // One sample per tick: the recorded frame is the streamed frame.
        let sample = await JoystickManager.shared.controlSample()

        if let creatureId = streamingCreature {
            let motionData = Data(sample.values).base64EncodedString()
            let streamFrameData = StreamFrameData(
                creatureId: creatureId, universe: streamingUniverse ?? activeUniverse,
                data: motionData)
            let streamResult = await server.streamFrame(streamFrameData: streamFrameData)
            switch streamResult {
            case .success:
                if streamFailureCount > 0 {
                    logger.info(
                        "Stream frames flowing again after \(self.streamFailureCount) failure(s)")
                    streamFailureCount = 0
                }
            case .failure(let error):
                streamFailureCount += 1
                if streamFailureCount % streamFailureLogInterval == 1 {
                    logger.warning(
                        "Failed to stream frame (\(self.streamFailureCount) consecutive): \(ServerError.detailedMessage(from: error))"
                    )
                }
            }

            await superviseIdleStream(sample)
        }

        if isRecording {
            motionDataBuffer.append(Data(sample.values))
        }
    }

    // MARK: - Idle stop (#326)

    /// Watches the joystick while a creature is streamed: warns, then ends live control if
    /// nobody touches it for the configured time. A recording, its preparation or a filming
    /// countdown streams too, and someone is there for it, so those are never warned or cut.
    /// A stream left running under any other activity (an orphan) is stopped like any other.
    private func superviseIdleStream(_ sample: JoystickControlSample) async {
        guard streamingCreature != nil else { return }

        let now = ContinuousClock.now
        let input = idleDetector.observe(
            axes: sample.idleAxes, buttons: sample.idleButtons, at: now)
        if currentActivity.isCapturing {
            idleDetector.reset(at: now)
        }

        let minutes = StreamingIdleStop.storedMinutes(in: .standard)
        let action = idleDetector.evaluate(
            at: now, timeout: StreamingIdleStop.timeout(minutes: minutes))

        if idleWarningActive && !idleDetector.isWarning {
            let reason: String
            if let input {
                reason = "joystick input (\(input))"
            } else if idleWarningGeneration != streamGeneration {
                reason = "the stream was restarted"
            } else {
                reason = "the setting is now \(StreamingIdleStop.label(minutes: minutes))"
            }
            await endIdleWarning(averted: reason)
        }

        switch action {
        case .none:
            return
        case .warn(let remaining):
            await beginIdleWarning(remaining: remaining, minutes: minutes, now: now)
        case .stop(let idleFor):
            await stopIdleStream(idleFor: idleFor, minutes: minutes)
        }
    }

    private func beginIdleWarning(
        remaining: Duration, minutes: Int, now: ContinuousClock.Instant
    ) async {
        guard let creatureId = streamingCreature else { return }
        let generation = streamGeneration
        let name = displayName(creatureId)
        let seconds = wholeSeconds(remaining, roundingUp: true)
        let idleSeconds = wholeSeconds(idleDetector.idleDuration(at: now))

        // Mark the warning before any await: a stop that lands meanwhile must see it to end it.
        idleWarningActive = true
        idleWarningGeneration = generation
        liveSession?.idleWarningStarted(remaining: remaining)
        // Outlast the warning a little: the stop (or a nudge) ends it, never running out.
        let controllerWarns = await JoystickManager.shared.startIdleStopWarning(
            lasting: remaining + .seconds(5))

        logger.notice(
            "Idle stop warning: live control of \(name, privacy: .public) (\(creatureId, privacy: .public)) idle \(idleSeconds)s; stopping in \(seconds)s (timeout \(minutes) min); DualSense warning: \(controllerWarns ? "yes" : "no controller", privacy: .public)"
        )
        guard generation == streamGeneration else { return }
        await AppState.shared.postNotice(
            "Streaming to \(name) stops in \(seconds) seconds unless the joystick moves.")
    }

    private func stopIdleStream(idleFor: Duration, minutes: Int) async {
        guard let creatureId = streamingCreature else { return }
        let name = displayName(creatureId)
        let idleSeconds = wholeSeconds(idleFor)
        let idleMinutes = max(1, idleSeconds / 60)

        if currentActivity == .streaming {
            logger.notice(
                "Idle stop: ending live control of \(name, privacy: .public) (\(creatureId, privacy: .public)) after \(idleSeconds)s without joystick input (timeout \(minutes) min)"
            )
        } else {
            logger.warning(
                "Idle stop: ending a stream to \(name, privacy: .public) (\(creatureId, privacy: .public)) left running while the activity was \(self.currentActivity.description, privacy: .public); idle \(idleSeconds)s (timeout \(minutes) min)"
            )
        }

        await endLiveControl(.idleTimeout, detail: "idle for \(idleSeconds)s")
        await AppState.shared.recordIdleStop(
            IdleStopRecord(
                creatureId: creatureId, creatureName: name, stoppedAt: Date(),
                idleMinutes: idleMinutes))
        await AppState.shared.postNotice(
            "Stopped streaming to \(name): no joystick input for \(StreamingIdleStop.label(minutes: idleMinutes))."
        )
    }

    /// Ends the controller's idle-stop warning, if one is running, and restores its light.
    /// `averted` says why, when the stream is carrying on (`nil` when it is stopping).
    private func endIdleWarning(averted reason: String?) async {
        guard idleWarningActive else { return }
        idleWarningActive = false
        if let reason {
            liveSession?.idleWarningAverted(reason: reason)
            let id = streamingCreature ?? "no stream"
            logger.notice(
                "Idle stop averted for \(self.displayName(id), privacy: .public) (\(id, privacy: .public)): \(reason, privacy: .public)"
            )
        }
        await JoystickManager.shared.cancelIdleStopWarning()
    }

    // MARK: - Helpers

    private func resolveStreamingCreatureName(_ id: CreatureIdentifier, generation: Int) async {
        let context = ModelContext(await SwiftDataStore.shared.container())
        let name: String?
        do {
            name = try CreatureModel.name(for: id, in: context)
        } catch {
            logger.warning(
                "Couldn't look up the name of creature \(id, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return
        }
        guard generation == streamGeneration, let name else { return }
        streamingCreatureName = name
        liveSession?.setCreatureName(name)
        logger.info("Live control of \(id, privacy: .public) is \(name, privacy: .public)")
    }

    private func noteJoystickKind(_ kind: SelectedJoystick, generation: Int) {
        guard generation == streamGeneration else { return }
        liveSession?.setJoystickKind(kind.telemetryName)
    }

    /// The streamed creature's name if it's known, otherwise its id.
    private func displayName(_ id: CreatureIdentifier) -> String {
        id == streamingCreature ? (streamingCreatureName ?? id) : id
    }

    private func wholeSeconds(_ duration: Duration, roundingUp: Bool = false) -> Int {
        let seconds = duration / .seconds(1)
        return Int(roundingUp ? seconds.rounded(.up) : seconds.rounded(.down))
    }

    /// Prepare the sound file for recording (download and arm for precise playback).
    ///
    /// **Two-Phase Recording Process:**
    /// This is phase 1 of 2 for synchronized recording. Call this method BEFORE the countdown
    /// timer begins to allow time for downloading and processing large sound files.
    ///
    /// **Workflow:**
    /// 1. Call `prepareSoundForRecording()` ← Downloads & processes audio (can be slow)
    /// 2. Play countdown warning tone (3.3-3.6 seconds)
    /// 3. Call `startRecording()` ← Starts audio at precise time + begins motion capture
    ///
    /// This separation ensures the 3.5-second countdown is consistent regardless of
    /// sound file size, and prevents audio/motion desynchronization.
    ///
    /// - Parameter soundFile: The sound file name from animation metadata (e.g., "music.wav")
    /// - Returns: `.success(())` if prepared, `.failure(AudioError)` with UI-displayable error
    func prepareSoundForRecording(soundFile: String) async -> Result<Void, AudioError> {
        guard !soundFile.isEmpty else {
            logger.info("no audio file, skipping preparation")
            return .success(())
        }

        logger.info("Preparing sound file for recording: \(soundFile)")
        let result = await AudioManager.shared.prepareAndArmSoundFile(fileName: soundFile)
        switch result {
        case .success:
            logger.info("Sound file prepared and armed successfully")
            return .success(())
        case .failure(let error):
            logger.error("Failed to prepare sound file: \(String(describing: error))")
            return .failure(error)
        }
    }

    /// Start recording and play the armed sound file at a precise time.
    ///
    /// **Two-Phase Recording Process:**
    /// This is phase 2 of 2 for synchronized recording. Must call `prepareSoundForRecording()`
    /// first, then wait for countdown, then call this method.
    ///
    /// **Precise Timing:**
    /// Uses `mach_absolute_time()` via `AudioManager.startArmedPreview()` to schedule
    /// audio playback at a sample-accurate time in the near future. This ensures:
    /// - Audio starts exactly when motion recording begins
    /// - No race conditions between audio and motion data
    /// - Consistent synchronization across all recording sessions
    ///
    /// **Timing Breakdown:**
    /// - `delaySoundStart: 0.2` = Schedule audio 200ms in future
    /// - `isRecording = true` = Begin motion capture immediately
    /// - Audio engine plays at precise host time (200ms later)
    ///
    /// - Parameter delaySoundStart: Delay in seconds before starting armed audio (default: 0.0)
    ///                              Recommended: 0.1-0.2s for best synchronization
    func startRecording(delaySoundStart: TimeInterval = 0.0) async {
        logger.info("CreatureManager told it's time to start recording!")

        // Reset recording state and buffer
        isRecording = false
        motionDataBuffer = []

        // Start the armed sound (if any) at a precise time using mach_absolute_time()
        await MainActor.run {
            let result = AudioManager.shared.startArmedPreview(in: delaySoundStart)
            switch result {
            case .success(let hostTime):
                logger.info("Started armed sound at host time: \(hostTime)")
            case .failure(let error):
                logger.debug(
                    "No armed sound to play (this is OK if no sound file): \(String(describing: error))"
                )
            }
        }

        // Begin recording motion data immediately
        isRecording = true
    }

    /// Called automatically when our state changes to idle
    func stopRecording() {
        isRecording = false
        logger.info("Stopped recording")
    }

    func drainMotionBuffer() -> [Data] {
        let buffer = motionDataBuffer
        motionDataBuffer = []
        return buffer
    }


    /// Play an animation on the server
    ///
    /// This tells the server which animation to play, and on what universe.
    func playStoredAnimationOnServer(animationId: AnimationIdentifier, universe: UniverseIdentifier)
        async -> Result<String, ServerError>
    {
        logger.debug("asking the server to play animation \(animationId) on universe \(universe)")

        guard !animationId.isEmpty else {
            let errorMessage = "Unable to play an animation with an empty animationId"
            logger.warning("Can't play animation: \(errorMessage)")
            return .failure(.dataFormatError(errorMessage))
        }

        let result = await server.playStoredAnimation(animationId: animationId, universe: universe)
        switch result {
        case .success(let message):
            logger.info("Animation scheduled: \(message)")
            return .success(message)
        case .failure(let error):
            logger.warning("Unable to schedule animation: \(error.localizedDescription)")
            return .failure(error)
        }
    }

    /// Interrupt current playback with an animation on the server
    ///
    /// This tells the server to interrupt any currently playing playlist, play the specified
    /// animation, and then resume the playlist if resumePlaylist is true.
    func interruptWithAnimation(
        animationId: AnimationIdentifier, universe: UniverseIdentifier, resumePlaylist: Bool = true
    ) async -> Result<String, ServerError> {
        logger.debug(
            "asking the server to interrupt with animation \(animationId) on universe \(universe), resumePlaylist: \(resumePlaylist)"
        )

        guard !animationId.isEmpty else {
            let errorMessage = "Unable to interrupt with an animation with an empty animationId"
            logger.warning("Can't interrupt animation: \(errorMessage)")
            return .failure(.dataFormatError(errorMessage))
        }

        let result = await server.interruptWithAnimation(
            animationId: animationId, universe: universe, resumePlaylist: resumePlaylist)
        switch result {
        case .success(let message):
            logger.info("Animation interrupt scheduled: \(message)")
            return .success(message)
        case .failure(let error):
            logger.warning("Unable to schedule animation interrupt: \(error.localizedDescription)")
            return .failure(error)
        }
    }
}
