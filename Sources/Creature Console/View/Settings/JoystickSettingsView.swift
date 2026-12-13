import Common
import CreatureAppSupport
import OSLog
import SwiftUI

struct JoystickSettingsView: View {
    @AppStorage("useOurJoystick") private var useOurJoystick: Bool = true
    @AppStorage("logJoystickPollEvents") var logJoystickPollEvents: Bool = false

    var body: some View {
        ZStack {

            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "gamecontroller")
                        .font(.system(size: 16, weight: .semibold))
                        .padding(8)
                        .glassEffect(
                            .regular.tint(.accentColor).interactive(), in: .rect(cornerRadius: 8))
                    Text("Joystick Settings")
                        .font(.largeTitle.bold())
                }
                .padding(.bottom, 8)

                GlassEffectContainer(spacing: 24) {
                    // Card: Joystick Options
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Options", systemImage: "gamecontroller")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            #if os(macOS)
                                Toggle("Use our joystick if available", isOn: $useOurJoystick)
                            #endif
                            Toggle("Log joystick poll events", isOn: $logJoystickPollEvents)
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }

                    // Card: Live Streaming
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Live Streaming", systemImage: "dot.radiowaves.left.and.right")
                            .font(.headline)
                        VStack(alignment: .leading, spacing: 8) {
                            StreamingIdleStopPicker()
                            Text(StreamingIdleStopPicker.explanation)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(24)
        }
    }
}

/// How long a live stream may go without joystick input before the Console stops it (#326).
/// Shared by the Joystick settings tab and the Apple TV's Settings list.
struct StreamingIdleStopPicker: View {
    @AppStorage(StreamingIdleStop.minutesKey) private var minutes = StreamingIdleStop.defaultMinutes

    static let explanation =
        "A stream nobody is driving still holds its creature, and the server won't play anything else on it. When the joystick sits untouched this long, the Console warns for \(Int(StreamingIdleStop.warningLead / .seconds(1))) seconds (the DualSense flashes and buzzes) and then stops streaming. Turn it off for filming."

    var body: some View {
        Picker("Stop streaming when the joystick is idle for", selection: $minutes) {
            ForEach(choices, id: \.self) { value in
                Text(StreamingIdleStop.label(minutes: value)).tag(value)
            }
        }
    }

    /// The standard choices, plus whatever is stored if it isn't one of them, so the picker
    /// never shows a blank selection.
    private var choices: [Int] {
        StreamingIdleStop.choices.contains(minutes)
            ? StreamingIdleStop.choices
            : (StreamingIdleStop.choices + [minutes]).sorted()
    }
}

#Preview {
    JoystickSettingsView()
}
