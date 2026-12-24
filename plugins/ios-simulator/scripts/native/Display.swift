import AppKit
import MetalKit
import IOSurface

enum PanelIssue: Error {
    case message(String)
}

// Sample the simulator's shared framebuffer directly. No video encoder, pixel readback or
// intermediate image on the presentation path. A single full-screen triangle fills the view.
final class Display: MTKView, MTKViewDelegate {
    private let source: UnsafeMutableRawPointer
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let slots = DispatchSemaphore(value: 2)
    private var texture: MTLTexture?
    private var surface: IOSurfaceRef?
    private(set) var imageSize: CGSize
    private(set) var count = 0
    // Count frames after the compositor presents them, separately from submissions.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var total = 0
        func add() { lock.withLock { total += 1 } }
        var value: Int { lock.withLock { total } }
    }
    private let presented = Counter()
    var presentedCount: Int { presented.value }
    var onResize: (() -> Void)?

    init(source: UnsafeMutableRawPointer, first: IOSurfaceRef) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(), let queue = gpu.makeCommandQueue() else {
            throw PanelIssue.message("无法初始化 Metal。")
        }
        self.source = source
        self.queue = queue
        imageSize = CGSize(width: IOSurfaceGetWidth(first), height: IOSurfaceGetHeight(first))
        let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Out {float4 position [[position]]; float2 uv;};
        vertex Out panelVertex(uint i [[vertex_id]]) {
            float2 uv = float2((i<<1)&2, i&2);
            return Out{float4(uv.x*2-1,1-uv.y*2,0,1),uv};
        }
        fragment half4 panelFragment(Out in [[stage_in]], texture2d<half> display [[texture(0)]]) {
            constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
            return half4(display.sample(s,in.uv).rgb,1);
        }
        """
        let library = try gpu.makeLibrary(source: shader, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "panelVertex")
        pipeline.fragmentFunction = library.makeFunction(name: "panelFragment")
        pipeline.colorAttachments[0].pixelFormat = .bgra8Unorm
        self.pipeline = try gpu.makeRenderPipelineState(descriptor: pipeline)
        super.init(frame: .zero, device: gpu)
        guard use(first) != nil else { throw PanelIssue.message("无法映射模拟器显示缓冲区。") }
        preferredFramesPerSecond = 60
        autoResizeDrawable = true
        isPaused = true
        enableSetNeedsDisplay = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        (layer as? CAMetalLayer)?.maximumDrawableCount = 2
        delegate = self
    }

    required init(coder: NSCoder) { fatalError() }

    private func use(_ current: IOSurfaceRef) -> MTLTexture? {
        if let cached = surface, IOSurfaceGetID(current) == IOSurfaceGetID(cached) { return texture }
        let width = IOSurfaceGetWidth(current), height = IOSurfaceGetHeight(current)
        guard width > 0, height > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead]
        guard let next = device?.makeTexture(descriptor: descriptor, iosurface: current, plane: 0) else { return nil }
        texture = next
        surface = current
        let size = CGSize(width: width, height: height)
        if imageSize != size { imageSize = size; onResize?() }
        return next
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        guard !isPaused, slots.wait(timeout: .now()) == .success else { return }
        guard let current = SPSurfaceCopy(source), let tex = use(current),
              let buffer = queue.makeCommandBuffer(), let pass = currentRenderPassDescriptor,
              let drawable = currentDrawable, let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            slots.signal()
            return
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(tex, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.addCompletedHandler { [slots] _ in slots.signal() }
        drawable.addPresentedHandler { [presented] frame in
            if frame.presentedTime > 0 { presented.add() }
        }
        buffer.present(drawable)
        buffer.commit()
        count += 1
    }
}

extension Display {
    func imageForClipboard() -> NSImage? {
        guard let surface = SPSurfaceCopy(source) else { return nil }
        let ci = CIImage(ioSurface: surface)
        guard let image = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        return NSImage(cgImage: image, size: imageSize)
    }
}
