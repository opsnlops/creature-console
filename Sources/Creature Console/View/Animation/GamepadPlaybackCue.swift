import SwiftUI

/// One pending playback across all windows. A button edge goes straight from GameController
/// to the action on the main actor, even for a tap shorter than the 20 ms control loop.
@MainActor
@Observable
final class GamepadPlaybackCue {
    struct Request {
        let owner: UUID
        let title: String
        let play: @MainActor () -> Void
    }

    private(set) var pending: Request?
    private(set) var buttonSymbol: String?
    private(set) var isPressed = false

    func arm(owner: UUID, title: String, play: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        pending = Request(owner: owner, title: title, play: play)
    }

    func cancel(owner: UUID) {
        guard pending?.owner == owner else { return }
        pending = nil
    }

    /// Connecting or replacing a controller establishes a baseline, never a press.
    func setController(symbol: String?, isPressed: Bool) {
        buttonSymbol = symbol
        self.isPressed = isPressed
    }

    func buttonChanged(isPressed: Bool) {
        guard buttonSymbol != nil, isPressed != self.isPressed else { return }
        self.isPressed = isPressed
        guard isPressed, let request = pending else { return }
        pending = nil
        request.play()
    }
}

extension View {
    func gamepadPlaybackCue(owner: UUID) -> some View {
        let cue = JoystickManager.shared.sixAxisJoystick.playbackCue
        let request = cue.pending
        return
            self
            .disabled(request?.owner == owner)
            .overlay {
                if let request, request.owner == owner {
                    ZStack {
                        Color.black.opacity(0.45).ignoresSafeArea()
                        VStack(spacing: 16) {
                            Text("Waiting for cue")
                                .font(.title.bold())
                            Text(request.title)
                                .font(.headline)
                            if let symbol = cue.buttonSymbol {
                                Image(systemName: symbol)
                                    .font(.system(size: 80, weight: .semibold))
                                Text(
                                    cue.isPressed ? "Release, then press to play" : "Press to play"
                                )
                                .font(.title2)
                            } else {
                                Label(
                                    "Connect a game controller to play",
                                    systemImage: "gamecontroller")
                            }
                            Button("Cancel", role: .cancel) {
                                cue.cancel(owner: owner)
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                            .tint(.red)
                            #if os(macOS) || os(iOS)
                                .keyboardShortcut(.cancelAction)
                            #endif
                        }
                        .multilineTextAlignment(.center)
                        .padding(28)
                        .glassEffect(.regular, in: .rect(cornerRadius: 24))
                        .padding()
                    }
                }
            }
            .onDisappear { cue.cancel(owner: owner) }
    }
}
