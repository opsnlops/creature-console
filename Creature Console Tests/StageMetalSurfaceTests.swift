import Foundation
import Testing
import simd

@testable import Creature_Console

@Suite("Stage target arrows")
struct StageTargetArrowTests {
    @Test("The visible chevron points from Caroll to Kenny and from Kenny to the camera")
    func pointsTowardTarget() throws {
        let caroll = SIMD3<Float>(-2.35, 0, -2.26)
        let kenny = SIMD3<Float>(-0.75, 0, -2.70)
        let size = CGSize(width: 520, height: 400)
        for view in [
            StageProjection(), StageProjection(orbit: 0, pitch: 0),
            StageProjection(orbit: 0, pitch: .pi / 2),
            StageProjection(orbit: 2.6, pitch: 0.77, zoom: 0.7),
        ] {
            let matrix = view.matrix(positions: [caroll, kenny], size: size)
            func screen(_ point: SIMD3<Float>) -> SIMD2<Float> {
                let p = StageProjection.point(point, matrix: matrix, size: size)
                return SIMD2(Float(p.x), Float(p.y))
            }
            for (start, target) in [(caroll, kenny), (kenny, .zero)] {
                let arrow = try #require(
                    StageTargetArrowhead(
                        from: start, to: target, projection: matrix, pointsPerMetre: 80))
                let ray = screen(target) - screen(start)
                let tip = screen(arrow.tip)
                let base = (screen(arrow.left) + screen(arrow.right)) / 2
                #expect(dot(normalize(tip - base), normalize(ray)) > 0.999)
                #expect(dot(tip - screen(start), ray) > 0)
                #expect(dot(screen(target) - tip, ray) > 0)
                #expect(distance(screen(arrow.left), screen(arrow.right)) > 0)
            }
        }
    }

    @Test("Coincident and end-on targets have no visible direction")
    func skipsCollapsedRays() {
        let front = StageProjection(orbit: 0, pitch: 0).matrix(
            positions: [.zero], size: CGSize(width: 400, height: 400))
        for start in [SIMD3<Float>.zero, SIMD3(0, 0, -2)] {
            #expect(
                StageTargetArrowhead(
                    from: start, to: .zero, projection: front, pointsPerMetre: 100) == nil)
        }
    }
}

#if os(macOS)
    import MetalKit

    @MainActor
    @Suite("Stage Metal surface")
    struct StageMetalSurfaceTests {
        @Test("A zero-scale sheet layer recovers when the view attaches or the display changes")
        func recoversBackingScale() throws {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                styleMask: .borderless, backing: .buffered, defer: false)
            let view = StageMetalSurface(
                frame: window.contentLayoutRect, device: MTLCreateSystemDefaultDevice())
            view.isPaused = true
            window.contentView = view
            defer { window.contentView = nil }
            let layer = try #require(view.layer as? CAMetalLayer)
            // Reproduce the state seen on entry to each callback in a SwiftUI sheet.
            // Checking drawableSize alone misses this failure even with valid textures.
            layer.contentsScale = 0
            view.viewDidMoveToWindow()
            #expect(layer.contentsScale == window.backingScaleFactor)
            layer.contentsScale = 0
            view.viewDidChangeBackingProperties()
            #expect(layer.contentsScale == window.backingScaleFactor)
        }
    }
#endif
