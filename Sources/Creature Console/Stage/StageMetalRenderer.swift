import MetalKit
import SwiftUI

@MainActor
final class StageMetalRenderer: NSObject, MTKViewDelegate {
    enum SetupError: LocalizedError {
        case unavailable
        var errorDescription: String? { "Metal rendering is unavailable on this device." }
    }

    let device: any MTLDevice
    let samples: Int
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let depth: any MTLDepthStencilState
    var scene: StageAimScene?

    init(device gpu: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) throws {
        guard let gpu, let commands = gpu.makeCommandQueue()
        else { throw SetupError.unavailable }
        device = gpu
        queue = commands
        samples = gpu.supportsTextureSampleCount(4) ? 4 : 1
        let library = try gpu.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "stageVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "stageFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        descriptor.rasterSampleCount = samples
        pipeline = try gpu.makeRenderPipelineState(descriptor: descriptor)
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = true
        guard let depthState = gpu.makeDepthStencilState(descriptor: state) else {
            throw SetupError.unavailable
        }
        depth = depthState
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let scene, let pass = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable, let buffer = encode(scene, pass: pass)
        else { return }
        buffer.present(drawable)
        buffer.commit()
    }

    func encode(_ scene: StageAimScene, pass: MTLRenderPassDescriptor) -> (any MTLCommandBuffer)? {
        guard
            let instances = device.makeBuffer(
                bytes: scene.blocks,
                length: MemoryLayout<StageAimScene.Block>.stride * scene.blocks.count),
            let commands = queue.makeCommandBuffer(),
            let encoder = commands.makeRenderCommandEncoder(descriptor: pass)
        else { return nil }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depth)
        var projection = scene.projection
        encoder.setVertexBytes(&projection, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        encoder.setVertexBuffer(instances, offset: 0, index: 1)
        encoder.drawPrimitives(
            type: .triangle, vertexStart: 0, vertexCount: 36,
            instanceCount: scene.blocks.count)
        encoder.endEncoding()
        return commands
    }

    // Compile once per viewport. No dependency on an installed offline Metal toolchain.
    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Block { float4x4 transform; float4 color; };
        struct Vertex { float4 position [[position]]; float4 color; };

        vertex Vertex stageVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant float4x4 &camera [[buffer(0)]],
                                  device const Block *blocks [[buffer(1)]]) {
            constexpr float2 corners[] = {
                {-1,-1},{1,-1},{1,1}, {-1,-1},{1,1},{-1,1}
            };
            uint face = vid / 6, axis = face / 2;
            float side = (face % 2) ? 1.0 : -1.0;
            float3 local;
            local[axis] = side;
            local[(axis+1)%3] = corners[vid%6].x;
            local[(axis+2)%3] = corners[vid%6].y;
            Block block = blocks[iid];
            float3 normal = normalize(block.transform[axis].xyz) * side;
            float light = 0.66 + 0.34 * max(0.0, dot(normal, normalize(float3(-0.4,0.8,0.55))));
            Vertex out;
            out.position = camera * block.transform * float4(local * 0.5, 1);
            out.color = float4(block.color.rgb * light, 1);
            return out;
        }

        fragment float4 stageFragment(Vertex in [[stage_in]]) { return in.color; }
        """
}

#if os(macOS)
    private typealias StageRepresentable = NSViewRepresentable

    /// During SwiftUI sheet presentation AppKit can attach the Metal layer at scale zero.
    /// The drawable still has the right pixel size and presents successfully, but is invisible.
    final class StageMetalSurface: MTKView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncBackingScale()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            syncBackingScale()
        }

        private func syncBackingScale() {
            guard let window, let layer, layer.contentsScale != window.backingScaleFactor else {
                return
            }
            layer.contentsScale = window.backingScaleFactor
            needsDisplay = true
        }
    }
#else
    private typealias StageRepresentable = UIViewRepresentable
    private typealias StageMetalSurface = MTKView
#endif

private struct MetalSurface: StageRepresentable {
    let renderer: StageMetalRenderer
    let scene: StageAimScene

    private func makeSurface() -> MTKView {
        let view = StageMetalSurface(frame: .zero, device: renderer.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.depthStencilPixelFormat = .depth32Float
        view.clearColor = MTLClearColorMake(0.055, 0.077, 0.12, 1)
        view.sampleCount = renderer.samples
        view.delegate = renderer
        return view
    }

    #if os(macOS)
        func makeNSView(context: Context) -> MTKView { makeSurface() }
        func updateNSView(_ view: MTKView, context: Context) {
            renderer.scene = scene
            view.needsDisplay = true
        }
    #else
        func makeUIView(context: Context) -> MTKView { makeSurface() }
        func updateUIView(_ view: MTKView, context: Context) {
            renderer.scene = scene
            view.setNeedsDisplay()
        }
    #endif
}

struct StageMetalView: View {
    let scene: StageAimScene
    @State private var renderer: StageMetalRenderer?
    @State private var failure: String?

    var body: some View {
        if let renderer {
            MetalSurface(renderer: renderer, scene: scene)
        } else if let failure {
            ContentUnavailableView(
                "Metal unavailable", systemImage: "cube",
                description: Text(failure))
        } else {
            ProgressView().task {
                do { renderer = try StageMetalRenderer() } catch {
                    failure = error.localizedDescription
                }
            }
        }
    }
}
