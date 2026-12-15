import Common
import SwiftUI
import simd

struct StageHead: Identifiable {
    let placement: StagePlacement
    let creature: Creature?
    let aim: StageAim
    let isSpeaker: Bool
    let isSelected: Bool
    var missingFrame = false

    var id: String { placement.creatureID }
    var name: String {
        creature?.name ?? (placement.creatureName.isEmpty ? id : placement.creatureName)
    }
}

/// Orthographic inspection camera. This transform affects only the viewport, never the
/// listener or the bearings. SwiftUI labels and Metal use the same clip-space positions.
struct StageProjection {
    var orbit: Float = 0.22
    var pitch: Float = 0.72
    var zoom: Float = 1

    func matrix(positions: [SIMD3<Float>], size: CGSize) -> simd_float4x4 {
        let right = SIMD3(cos(orbit), 0, -sin(orbit))
        let back = SIMD3(sin(orbit) * cos(pitch), sin(pitch), cos(orbit) * cos(pitch))
        let up = cross(back, right)
        var low = SIMD2<Float>.zero
        var high = low
        for p in positions {
            let xy = SIMD2(dot(right, p), dot(up, p))
            low = simd_min(low, xy)
            high = simd_max(high, xy)
        }
        let centre = (low + high) * 0.5
        let half = (high - low) * 0.5 + SIMD2<Float>(0.65, 0.85)
        let aspect = Float(max(1, size.width) / max(1, size.height))
        let scale = zoom / max(half.y, half.x / aspect, 1.1)
        return simd_float4x4(rows: [
            SIMD4(right, -centre.x) * (scale / aspect),
            SIMD4(up, -centre.y) * scale,
            SIMD4(-back * 0.025, 0.5),
            SIMD4(0, 0, 0, 1),
        ])
    }

    static func point(_ p: SIMD3<Float>, matrix: simd_float4x4, size: CGSize) -> CGPoint {
        let clip = matrix * SIMD4(p, 1)
        return CGPoint(
            x: CGFloat(1 + clip.x) * size.width / 2,
            y: CGFloat(1 - clip.y) * size.height / 2)
    }
}

/// Keep the chevron facing the inspection view as it orbits.
struct StageTargetArrowhead {
    let tip: SIMD3<Float>
    let left: SIMD3<Float>
    let right: SIMD3<Float>
    let width: Float

    init?(
        from start: SIMD3<Float>, to target: SIMD3<Float>,
        projection: simd_float4x4, pointsPerMetre: Float
    ) {
        let depth = projection.transpose.columns.2
        let back = normalize(-SIMD3(depth.x, depth.y, depth.z))
        let delta = target - start
        let lateral = cross(back, delta)
        let span = length(lateral)
        // An end-on ray has no visible direction.
        guard span * pointsPerMetre >= 8 else { return nil }
        let side = lateral / span
        let forward = cross(side, back)
        let size = min(span * 0.22, max(0.08, 10 / pointsPerMetre))
        width = size * 0.29
        // Stay near the originating head so rays converging on one speaker are
        // distinguishable. Clear the beak and lift the wings above coincident beams.
        let reach = min(span * 0.65, max(0.5, 0.32 + size * 1.25))
        tip = start + delta * (reach / span) + back * 0.02
        let base = tip - forward * size
        left = base + side * (size * 0.62)
        right = base - side * (size * 0.62)
    }
}

/// A single instanced draw covers the articulated blocks, sight lines and metre grid.
struct StageAimScene {
    struct Block {
        var transform: simd_float4x4
        var color: SIMD4<Float>
    }

    let projection: simd_float4x4
    private(set) var blocks: [Block] = []

    init(heads: [StageHead], projection: simd_float4x4, pointsPerMetre: Float, allRays: Bool) {
        self.projection = projection
        let floor = min(0, heads.map { $0.placement.y }.min() ?? 0) - 0.58
        let grid = SIMD3<Float>(0.15, 0.21, 0.3)
        let gold = SIMD3<Float>(1, 0.75, 0.24)
        let cyan = SIMD3<Float>(0.22, 0.94, 1)
        for index in -5...5 {
            let tint = index == 0 ? grid * 1.7 : grid
            block([Float(index), floor, 0], [0.009, 0.005, 10], tint)
            block([0, floor, Float(index)], [10, 0.005, 0.009], tint)
        }
        // The virtual lens is precisely at the origin and looks down −Z.
        block([0, 0, 0.12], [0.24, 0.16, 0.15], gold)
        block([0, 0, 0.03], [0.12, 0.12, 0.06], [1, 0.95, 0.71])
        block([0, floor / 2, 0.12], [0.025, -floor, 0.025], grid * 2)
        for head in heads {
            let p = head.placement.position
            let aim = head.aim
            let active = aim.pan?.degrees != nil || aim.elevation?.degrees != nil
            let tint =
                head.isSelected ? cyan : active ? SIMD3(0.47, 0.65, 0.99) : SIMD3(0.46, 0.5, 0.58)
            let radians = Float.pi / 180
            let body = simd_quatf(angle: -head.placement.yaw * radians, axis: [0, 1, 0])
            let yaw = simd_quatf(angle: -(aim.pan?.degrees ?? 0) * radians, axis: [0, 1, 0])
            let tilt = simd_quatf(angle: -(aim.elevation?.degrees ?? 0) * radians, axis: [1, 0, 0])
            let roll = simd_quatf(angle: (aim.cock?.degrees ?? 0) * radians, axis: [0, 0, 1])
            let neck = body * yaw * tilt * roll
            let height = p.y - floor
            block(p - [0, height / 2, 0], [0.035, height, 0.035], grid * 2)
            block(p - [0, height, 0], [0.32, 0.024, 0.32], tint * 0.5, body)
            block(p - [0, 0.29, 0], [0.27, 0.31, 0.23], tint * 0.68, body)
            block(p + body.act([0, -0.28, 0.125]), [0.03, 0.22, 0.025], [1, 1, 1], body)
            block(p, [0.32, 0.24, 0.26], tint, neck)
            block(p + neck.act([0, 0, 0.14]), [0.27, 0.105, 0.025], grid * 0.55, neck)
            let beak = head.isSpeaker ? gold : SIMD3<Float>(0.91, 0.94, 1)
            block(p + neck.act([0, 0, 0.20]), [0.115, 0.045, 0.16], beak, neck)
            let opening = Float(aim.mouth ?? 0) / 255
            block(
                p + neck.act([0, -0.041 - opening * 0.07, 0.2]), [0.10, 0.025, 0.14],
                beak, neck * simd_quatf(angle: opening * 0.55, axis: [1, 0, 0]))
            guard head.isSelected || allRays else { continue }
            if let target = aim.target {
                let delta = target - p
                let count = max(1, Int(length(delta) / 0.13))
                let step = delta / Float(count)
                for i in 0..<count {
                    beam(p + step * Float(i), p + step * (Float(i) + 0.52), gold, width: 0.018)
                }
                if let arrow = StageTargetArrowhead(
                    from: p, to: target, projection: projection, pointsPerMetre: pointsPerMetre)
                {
                    beam(arrow.left, arrow.tip, gold, width: arrow.width)
                    beam(arrow.right, arrow.tip, gold, width: arrow.width)
                }
            }
            if active {
                let distance = aim.target.map { length($0 - p) } ?? 1.6
                let end = p + aim.direction * max(0.45, distance)
                beam(p, end, cyan, width: head.isSelected ? 0.019 : 0.011)
                block(end, [0.045, 0.045, 0.045], cyan)
            }
        }
    }

    private mutating func beam(
        _ start: SIMD3<Float>, _ end: SIMD3<Float>, _ color: SIMD3<Float>, width: Float
    ) {
        let delta = end - start
        guard length(delta) > 0.0001 else { return }
        block(
            (start + end) * 0.5, [width, width, length(delta)], color,
            simd_quatf(from: [0, 0, 1], to: normalize(delta)))
    }

    private mutating func block(
        _ centre: SIMD3<Float>, _ size: SIMD3<Float>, _ color: SIMD3<Float>,
        _ rotation: simd_quatf = simd_quatf(real: 1, imag: .zero)
    ) {
        var transform = simd_float4x4(rotation)
        transform.columns.0 *= size.x
        transform.columns.1 *= size.y
        transform.columns.2 *= size.z
        transform.columns.3 = SIMD4(centre, 1)
        blocks.append(Block(transform: transform, color: SIMD4(color, 1)))
    }
}
