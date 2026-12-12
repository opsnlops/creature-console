/// Filming lead-in: a countdown, then the bundled clap ("alignment sound") that lines footage up
/// with audio in Final Cut Pro, then whatever is being filmed. Shared by "Play Animation for
/// Filming" (animation list) and "Play for Filming" (exchange list, creature-console#322).
import AVFoundation
import Common
import OSLog
import SwiftUI

enum FilmingPhase: Equatable {
    case countdown(secondsRemaining: Int)
    case playingCue
}

struct FilmingCountdownOverlay: View {
    let phase: FilmingPhase
    let onCancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45)
                .ignoresSafeArea()

            VStack(spacing: 24) {
                switch phase {
                case .countdown(let secondsRemaining):
                    Text("\(secondsRemaining)")
                        .font(.system(size: 160, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(radius: 8)
                    Text(
                        secondsRemaining == 0
                            ? "Alignment starting" : "Starting in \(secondsRemaining)"
                    )
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                case .playingCue:
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 120, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 8)
                    Text("Playing Alignment Sound")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }

                Button(role: .cancel) {
                    onCancel()
                } label: {
                    Label("Cancel", systemImage: "xmark.circle.fill")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(.red)
            }
            .padding(40)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
            .shadow(radius: 24)
        }
    }
}

/// Runs the filming lead-in and then hands off to the caller's `action`.
///
/// One instance per screen, held in `@State`; the overlay reads `phase`. Only one lead-in runs
/// at a time — starting another cancels the first — and the robot is in
/// `.countingDownForFilming` for its duration, so joystick lights and the rest of the UI follow
/// along through `AppState`.
@MainActor
@Observable
final class FilmingCue {

    /// What the overlay should show; `nil` when no lead-in is running.
    private(set) var phase: FilmingPhase?

    /// True from `start` until the lead-in finishes, fails or is cancelled. Observed (not
    /// derived from `task`) so buttons gated on it re-enable the moment a take ends.
    private(set) var isRunning = false

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifies the current run, so a cancelled run's cleanup never clobbers a newer one.
    @ObservationIgnored private var runID = UUID()
    @ObservationIgnored private var cueDurationCache: TimeInterval?

    private static let cueName = "animationAlignmentSound"
    private static let cueExtension = "flac"
    /// Used only when the bundled clap's duration can't be read.
    private static let fallbackCueDuration: TimeInterval = 2.0

    private let logger = Logger(
        subsystem: "io.opsnlops.CreatureConsole", category: "FilmingCue")

    /**
     Count down, play the clap, wait for it to finish, then run `action`.

     - Parameters:
       - countdownSeconds: Whole seconds to count down; `0` shows a brief "starting" beat.
       - onCueFailure: Called with a user-facing message when the clap can't play. `action`
         is not run then — footage without the clap can't be aligned.
       - action: What to film. Runs on the main actor right after the clap; it should start
         its own work (e.g. a `Task` calling the server) and return.
     */
    func start(
        countdownSeconds: Int,
        onCueFailure: @escaping @MainActor (String) -> Void,
        action: @escaping @MainActor () -> Void
    ) {
        task?.cancel()
        let id = UUID()
        runID = id
        isRunning = true
        task = Task { [weak self] in
            await self?.run(
                id: id, countdownSeconds: max(0, countdownSeconds), onCueFailure: onCueFailure,
                action: action)
        }
    }

    /// Stop a running lead-in; `action` won't run.
    func cancel() {
        guard isRunning else { return }
        logger.debug("Cancelling filming lead-in")
        task?.cancel()
        finish(id: runID)
    }

    private func run(
        id: UUID, countdownSeconds: Int,
        onCueFailure: @MainActor (String) -> Void,
        action: @MainActor () -> Void
    ) async {
        await AppState.shared.setCurrentActivity(.countingDownForFilming)
        defer { finish(id: id) }

        do {
            if countdownSeconds > 0 {
                for remaining in stride(from: countdownSeconds, through: 1, by: -1) {
                    try Task.checkCancellation()
                    show(.countdown(secondsRemaining: remaining))
                    try await Task.sleep(for: .seconds(1))
                }
            } else {
                try Task.checkCancellation()
                show(.countdown(secondsRemaining: 0))
                try await Task.sleep(for: .milliseconds(300))
            }

            try Task.checkCancellation()
            show(.playingCue)

            let cueDuration = await loadCueDuration() ?? Self.fallbackCueDuration
            if case .failure(let error) = AudioManager.shared.playBundledSound(
                name: Self.cueName, extension: Self.cueExtension)
            {
                let message = Self.message(for: error)
                logger.warning("Alignment sound playback failed: \(message)")
                onCueFailure(message)
                return
            }

            try await Task.sleep(for: .seconds(max(cueDuration, 0)))
            try Task.checkCancellation()
            show(nil)
            action()
        } catch is CancellationError {
            logger.debug("Filming lead-in cancelled")
        } catch {
            logger.error("Filming lead-in failed: \(error.localizedDescription)")
            onCueFailure("Filming countdown failed: \(error.localizedDescription)")
        }
    }

    /// Clear the run's state — only if `id` is still the current run, so a cancelled run
    /// finishing late can't wipe out the lead-in that replaced it.
    private func finish(id: UUID) {
        guard id == runID, isRunning || phase != nil else { return }
        task = nil
        isRunning = false
        show(nil)
        Task { await AppState.shared.setCurrentActivity(.idle) }
    }

    private func show(_ newPhase: FilmingPhase?) {
        withAnimation(.easeInOut(duration: 0.2)) {
            phase = newPhase
        }
    }

    private func loadCueDuration() async -> TimeInterval? {
        if let cueDurationCache { return cueDurationCache }

        guard let url = Bundle.main.url(forResource: Self.cueName, withExtension: Self.cueExtension)
        else {
            logger.warning("Alignment sound asset not found in bundle")
            return nil
        }

        do {
            let seconds = CMTimeGetSeconds(try await AVURLAsset(url: url).load(.duration))
            guard seconds.isFinite, seconds > 0 else {
                logger.warning("Alignment sound duration is not usable: \(seconds)")
                return nil
            }
            cueDurationCache = seconds
            return seconds
        } catch {
            logger.warning(
                "Failed to load alignment sound duration: \(error.localizedDescription)")
            return nil
        }
    }

    private static func message(for error: AudioError) -> String {
        switch error {
        case .fileNotFound(let message),
            .noAccess(let message),
            .systemError(let message),
            .failedToLoad(let message):
            return message
        }
    }
}
