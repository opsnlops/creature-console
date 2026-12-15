import Common
import SwiftUI

struct StageAimViewport: View {
    let heads: [StageHead]
    let preview: Bool
    @Binding var selected: String
    @State private var camera = StageProjection()
    @GestureState private var drag = CGSize.zero
    @State private var allRays = false
    @State private var labels = true

    private func rotated(_ delta: CGSize) -> StageProjection {
        var result = camera
        result.orbit -= Float(delta.width) / 150
        result.pitch = min(.pi / 2, max(0, camera.pitch + Float(delta.height) / 150))
        return result
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Top") { camera = StageProjection(orbit: 0, pitch: .pi / 2) }
                Button("Front") { camera = StageProjection(orbit: 0, pitch: 0) }
                Button("Reset view", systemImage: "arrow.counterclockwise") {
                    camera = StageProjection()
                }.labelStyle(.iconOnly)
                Slider(value: $camera.zoom, in: 0.6...2.5) {
                    Text("Zoom")
                }.labelsHidden().frame(maxWidth: 110)
                Spacer()
                Toggle("All rays", isOn: $allRays).toggleStyle(.button)
                Toggle("Labels", systemImage: "tag", isOn: $labels)
                    .toggleStyle(.button).labelStyle(.iconOnly)
            }
            .controlSize(.small)

            VStack(spacing: 0) {
                GeometryReader { proxy in
                    let size = proxy.size
                    let matrix = rotated(drag).matrix(
                        positions: heads.map { $0.placement.position }, size: size)
                    let origin = StageProjection.point(.zero, matrix: matrix, size: size)
                    // Keep the label beyond the head or camera even when zoomed in.
                    let pointsPerMetre =
                        size.width * CGFloat(hypot(matrix.columns.0.x, matrix.columns.2.x)) / 2
                    let hitSize = max(38, pointsPerMetre * 0.44)
                    ZStack {
                        StageMetalView(
                            scene: StageAimScene(
                                heads: heads, projection: matrix,
                                pointsPerMetre: Float(pointsPerMetre), allRays: allRays)
                        )
                        .frame(width: size.width, height: size.height)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture().updating($drag) { value, state, _ in
                                state = value.translation
                            }.onEnded { camera = rotated($0.translation) })
                        Label("Camera · You", systemImage: "video.fill")
                            .font(.caption.bold()).foregroundStyle(.yellow)
                            .padding(5).background(.black.opacity(0.72), in: Capsule())
                            .position(
                                x: origin.x,
                                y: min(size.height - 14, origin.y + 16 + pointsPerMetre * 0.46)
                            )
                            .allowsHitTesting(false)
                        ForEach(heads) { head in
                            let point = StageProjection.point(
                                head.placement.position, matrix: matrix, size: size)
                            Button {
                                selected = head.id
                            } label: {
                                VStack(spacing: 4) {
                                    if labels || head.isSelected {
                                        HStack(spacing: 3) {
                                            if head.isSpeaker {
                                                Image(systemName: "mic.fill").foregroundStyle(
                                                    .yellow)
                                            }
                                            Text(head.name).lineLimit(1)
                                            if head.missingFrame {
                                                Image(systemName: "minus.circle")
                                                    .accessibilityLabel("No frame")
                                            }
                                        }
                                        .font(.caption.bold())
                                        .foregroundStyle(
                                            head.isSpeaker
                                                ? Color.yellow : head.isSelected ? .cyan : .white
                                        )
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(.black.opacity(0.78), in: Capsule())
                                    }
                                    Color.clear.frame(width: hitSize, height: hitSize)
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(head.name)
                            .position(x: point.x, y: point.y - (labels || head.isSelected ? 14 : 0))
                            .zIndex(head.isSelected ? 1 : 0)
                        }
                    }
                }
                if let head = heads.first(where: \.isSelected) {
                    readout(head)
                }
            }
            .clipShape(.rect(cornerRadius: 14))
            HStack {
                Label(preview ? "Predicted" : "Recorded", systemImage: "arrow.up.right")
                    .foregroundStyle(.teal)
                Label("Target", systemImage: "arrow.right")
                    .foregroundStyle(.yellow)
                Spacer()
                Text("Drag to orbit · 1 m grid").foregroundStyle(.secondary)
            }.font(.caption)
        }
    }

    private func readout(_ head: StageHead) -> some View {
        let pan = head.aim.pan
        let speaker = heads.first(where: \.isSpeaker)
        let target =
            head.aim.target == nil
            ? "No target" : (head.isSpeaker || speaker == nil ? "Camera" : speaker?.name ?? "—")
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(head.name).foregroundStyle(.cyan)
                if let angle = pan?.degrees, let byte = pan?.byte {
                    Text("Pan \(angle, specifier: "%+.1f")° · Byte \(byte)")
                } else {
                    Text(head.missingFrame ? "No frame" : "Pan unavailable")
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 3) {
                Text(target).foregroundStyle(.yellow)
                if let requested = pan?.requested {
                    Text("Target \(requested, specifier: "%+.1f")°")
                } else {
                    Text("—")
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 3) {
                Text("Angular gap").foregroundStyle(.white.opacity(0.8))
                if let angle = head.aim.separation {
                    Text("\(angle, specifier: "%.1f")°")
                } else {
                    Text("—")
                }
            }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(.white)
        .padding(12)
        .background(Color(red: 0.04, green: 0.063, blue: 0.10))
    }
}
