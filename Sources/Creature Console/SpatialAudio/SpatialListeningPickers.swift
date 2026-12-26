#if os(macOS) || os(iOS) || os(tvOS)
    import SwiftUI

    /// Output and connection choices shared by every live listening surface. Output can change
    /// while listening; the connection sets how playback starts, so it can't.
    struct SpatialListeningPickers: View {
        @Binding var outputMode: SpatialOutputMode
        @Binding var connection: SpatialListeningConnection
        /// The connection only matters when audio comes through the relay.
        var showsConnection = true
        var isListening = false

        var body: some View {
            Picker("Output", selection: $outputMode) {
                ForEach(SpatialOutputMode.allCases) { Text($0.label).tag($0) }
            }
            #if !os(tvOS)
                .pickerStyle(.segmented)
            #endif
            caption(outputMode.help)

            if showsConnection {
                Picker("Connection", selection: $connection) {
                    ForEach(SpatialListeningConnection.allCases) { Text($0.label).tag($0) }
                }
                .disabled(isListening)
                caption(connection.help)
            }
        }

        private func caption(_ text: String) -> some View {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
#endif
