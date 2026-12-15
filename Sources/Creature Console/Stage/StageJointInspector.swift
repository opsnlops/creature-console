import Common
import SwiftUI

struct StageJointInspector: View {
    let head: StageHead
    @Binding var override: GazeConfig?
    let preview: Bool

    private var configuration: GazeConfig { override ?? head.creature?.gaze ?? GazeConfig() }

    var body: some View {
        Section(override == nil ? "Current calibration" : "Local calibration") {
            joint("Pan", head.aim.pan)
            joint("Elevation", head.aim.elevation)
            joint("Cock", head.aim.cock)
            if let creature = head.creature {
                DisclosureGroup("Try a joint mapping") {
                    mapping("Pan", \.pan, range: 55, creature: creature)
                    mapping("Elevation", \.elevation, range: 25, creature: creature)
                    mapping("Cock", \.cock, range: 20, creature: creature)
                    Button("Restore creature settings") { override = nil }.disabled(override == nil)
                    Text(
                        "Changes last only while this window is open. Endpoints are degrees at bytes 0 and 255."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func joint(_ name: String, _ reading: StageAim.Joint?) -> some View {
        if let reading {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(
                    name, value: reading.degrees.map { String(format: "%+.1f°", $0) } ?? "—"
                )
                .fontWeight(.medium)
                let axis = reading.axis
                if let slot = reading.slot {
                    Text(
                        "\(axis.input) · slot \(slot) · \(axis.degreesAtMin, specifier: "%g")° to \(axis.degreesAtMax, specifier: "%g")°"
                    )
                } else {
                    Text("Missing input “\(axis.input)”").foregroundStyle(.orange)
                }
                if !axis.isValid {
                    Text("Invalid calibration").foregroundStyle(.orange)
                } else if let byte = reading.byte {
                    ProgressView(value: Double(byte), total: 255)
                    Text(preview ? "Predicted byte \(byte)" : "Recorded byte \(byte)")
                        .foregroundStyle(byte == 0 || byte == 255 ? Color.orange : .primary)
                } else if !preview && reading.slot != nil {
                    Text("No byte at this frame").foregroundStyle(.orange)
                }
                if let angle = reading.requested, let byte = reading.referenceByte {
                    Text("Target \(angle, specifier: "%+.1f")° · clipped byte \(byte)")
                    if reading.outsideTravel {
                        Label("Outside joint travel", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }
            .font(.caption.monospacedDigit())
        } else {
            LabeledContent(name, value: "Unmapped").foregroundStyle(.secondary)
        }
    }

    private func mapping(
        _ name: String, _ key: WritableKeyPath<GazeConfig, GazeAxis?>,
        range: Float, creature: Creature
    ) -> some View {
        let input = Binding<String>(
            get: { configuration[keyPath: key]?.input ?? "" },
            set: { value in
                var config = configuration
                var axis =
                    config[keyPath: key]
                    ?? GazeAxis(input: value, degreesAtMin: -range, degreesAtMax: range)
                axis.input = value
                config[keyPath: key] = value.isEmpty ? nil : axis
                override = config
            })
        func endpoint(_ field: WritableKeyPath<GazeAxis, Float>) -> Binding<Float> {
            Binding(
                get: { configuration[keyPath: key]?[keyPath: field] ?? 0 },
                set: { value in
                    guard value.isFinite else { return }
                    var config = configuration
                    config[keyPath: key]?[keyPath: field] = value
                    override = config
                })
        }
        return VStack {
            Picker(name, selection: input) {
                Text("Unmapped").tag("")
                ForEach(creature.inputs, id: \.name) { item in
                    Text("\(item.name) [\(item.slot)]").tag(item.name)
                }
            }
            if configuration[keyPath: key] != nil {
                HStack {
                    TextField("0", value: endpoint(\.degreesAtMin), format: .number)
                    TextField("255", value: endpoint(\.degreesAtMax), format: .number)
                }.textFieldStyle(.roundedBorder)
            }
        }
    }
}
