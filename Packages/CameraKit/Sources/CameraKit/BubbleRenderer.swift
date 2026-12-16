import CoreVideo
import Metal
import QuartzCore
import Synchronization

/// Draws frames into the bubble's Metal layer on its own queue, so neither the main thread nor the camera pipeline ever
/// waits for the display. Only the newest frame counts; older ones waiting to be drawn are skipped.
// @unchecked: mutable state is in `state` (a Mutex) or marked as used on `queue` only; CAMetalLayer's drawables may be
// requested from any one thread at a time, which `queue` guarantees.
final class BubbleRenderer: @unchecked Sendable {
    /// How the picture is placed, in pixels.
    struct Layout: Equatable, Sendable {
        var size: CGSize = .zero
        var shape: BubbleShape = .circle
    }

    private struct State {
        var layout = Layout()
        var frame: CVPixelBuffer?
        var isVisible = false
        var isScheduled = false
        var drawnFrames = 0
    }

    private struct Uniforms {
        var size: SIMD2<Float>
        var halfShape: SIMD2<Float>
        var textureScale: SIMD2<Float>
        var radius: Float
    }

    /// Corner radius of the rounded rectangle as a share of its shorter side.
    static let cornerRadiusShare: CGFloat = 0.12
    /// From this alpha on, a pixel counts as part of the picture for the mouse. Low, so soft hair still belongs to it.
    private static let visibleAlpha: UInt8 = 64

    let layer: CAMetalLayer
    let device: any MTLDevice
    private let commands: any MTLCommandQueue
    private let pipelineState: any MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let queue = DispatchQueue(
        label: "com.raykibul.chalkcast.camera.bubble",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    private let state = Mutex(State())
    /// Copy of the frame with smaller versions of itself, for smooth scaling. Used on `queue` only.
    private var mipmapped: (any MTLTexture)?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.shaders, options: nil)
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "bubbleVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "bubbleFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard let pipelineState = try? device.makeRenderPipelineState(descriptor: descriptor), let cache else {
            return nil
        }
        self.device = device
        self.commands = commands
        self.pipelineState = pipelineState
        textureCache = cache

        layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = PixelBuffers.sRGB
        layer.isOpaque = false
        layer.backgroundColor = nil
        layer.framebufferOnly = true
    }

    var drawnFrames: Int { state.withLock { $0.drawnFrames } }

    // MARK: Input from any thread

    /// Shows a new frame; nil makes the bubble completely transparent.
    func show(_ frame: CVPixelBuffer?) { update { $0.frame = frame } }

    func setLayout(_ layout: Layout) {
        update { $0.layout = layout }
    }

    /// Nothing is drawn while the bubble is in no window.
    func setVisible(_ isVisible: Bool) { update { $0.isVisible = isVisible } }

    /// Whether something can be seen at a point, in pixels from the top left. Follows the fragment shader below.
    func isVisible(at point: CGPoint) -> Bool {
        let (frame, layout) = state.withLock { ($0.frame, $0.layout) }
        guard let frame, layout.size.width >= 1, layout.size.height >= 1 else { return false }
        let offset = CGPoint(x: point.x - layout.size.width / 2, y: point.y - layout.size.height / 2)
        let shorter = min(layout.size.width, layout.size.height)
        let (half, radius): (CGSize, CGFloat) =
            switch layout.shape {
            case .circle: (CGSize(width: shorter / 2, height: shorter / 2), shorter / 2)
            case .roundedRect:
                (CGSize(width: layout.size.width / 2, height: layout.size.height / 2), shorter * Self.cornerRadiusShare)
            }
        let corner = CGPoint(x: abs(offset.x) - half.width + radius, y: abs(offset.y) - half.height + radius)
        guard hypot(max(corner.x, 0), max(corner.y, 0)) + min(max(corner.x, corner.y), 0) <= radius else {
            return false
        }

        let picture = CGSize(width: CVPixelBufferGetWidth(frame), height: CVPixelBufferGetHeight(frame))
        let filled = PixelBuffers.aspectFill(picture, in: CGRect(origin: .zero, size: layout.size)).size
        let x = Int((offset.x / filled.width + 0.5) * picture.width)
        let y = Int((offset.y / filled.height + 0.5) * picture.height)
        guard x >= 0, y >= 0, x < Int(picture.width), y < Int(picture.height),
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
        else { return false }
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return false }
        return bytes[y * CVPixelBufferGetBytesPerRow(frame) + x * 4 + 3] >= Self.visibleAlpha
    }

    private func update(_ change: (inout State) -> Void) {
        let needsDraw = state.withLock { state -> Bool in
            change(&state)
            guard state.isVisible, !state.isScheduled, state.layout.size.width >= 1, state.layout.size.height >= 1
            else { return false }
            state.isScheduled = true
            return true
        }
        if needsDraw { queue.async { [weak self] in self?.drawNewest() } }
    }

    // MARK: Drawing, on `queue`

    private func drawNewest() {
        let (frame, layout, isVisible) = state.withLock { state in
            state.isScheduled = false
            return (state.frame, state.layout, state.isVisible)
        }
        guard isVisible else { return }
        if layer.drawableSize != layout.size { layer.drawableSize = layout.size }
        guard let drawable = layer.nextDrawable(), let buffer = commands.makeCommandBuffer() else { return }
        encode(frame, layout: layout, into: drawable.texture, with: buffer)
        buffer.present(drawable)
        buffer.commit()
        state.withLock { $0.drawnFrames += 1 }
    }

    /// Draws into any texture and waits; for tests.
    func draw(_ frame: CVPixelBuffer?, layout: Layout, into target: any MTLTexture) {
        queue.sync {
            guard let buffer = commands.makeCommandBuffer() else { return }
            encode(frame, layout: layout, into: target, with: buffer)
            buffer.commit()
            buffer.waitUntilCompleted()
        }
    }

    private func encode(
        _ frame: CVPixelBuffer?,
        layout: Layout,
        into target: any MTLTexture,
        with buffer: any MTLCommandBuffer
    ) {
        let source = frame.flatMap { prepare($0, with: buffer) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        guard let source else { return }

        let picture = CGSize(width: source.width, height: source.height)
        let filled = PixelBuffers.aspectFill(picture, in: CGRect(origin: .zero, size: layout.size)).size
        let shorter = min(layout.size.width, layout.size.height)
        let halfShape: SIMD2<Float> =
            switch layout.shape {
            case .circle: SIMD2(repeating: Float(shorter / 2))
            case .roundedRect: SIMD2(Float(layout.size.width / 2), Float(layout.size.height / 2))
            }
        var uniforms = Uniforms(
            size: SIMD2(Float(layout.size.width), Float(layout.size.height)),
            halfShape: halfShape,
            textureScale: SIMD2(
                Float(layout.size.width / filled.width),
                Float(layout.size.height / filled.height)
            ),
            radius: Float(layout.shape == .circle ? shorter / 2 : shorter * Self.cornerRadiusShare)
        )
        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// Copies the frame to a texture with mipmaps. A small bubble on a standard display shows 720 lines in 140; without
    /// them fine detail would flicker.
    private func prepare(_ frame: CVPixelBuffer, with buffer: any MTLCommandBuffer) -> (any MTLTexture)? {
        let width = CVPixelBufferGetWidth(frame)
        let height = CVPixelBufferGetHeight(frame)
        var wrapped: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil,
            textureCache,
            frame,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &wrapped
        )
        guard let wrapped, let texture = CVMetalTextureGetTexture(wrapped) else { return nil }
        if mipmapped == nil || mipmapped?.width != width || mipmapped?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: true
            )
            descriptor.storageMode = .private
            descriptor.usage = .shaderRead
            mipmapped = device.makeTexture(descriptor: descriptor)
        }
        guard let mipmapped, let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: width, height: height, depth: 1),
            to: mipmapped,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin()
        )
        blit.generateMipmaps(for: mipmapped)
        blit.endEncoding()
        // The GPU reads the camera buffer after this returns, so it must not be recycled before then.
        let inUse = InUse(frame: frame, texture: wrapped)
        buffer.addCompletedHandler { _ in withExtendedLifetime(inUse) {} }
        return mipmapped
    }

    // @unchecked: only kept alive, never accessed.
    private struct InUse: @unchecked Sendable {
        let frame: CVPixelBuffer
        let texture: CVMetalTexture
    }

    private static let shaders = """
        #include <metal_stdlib>
        using namespace metal;

        struct Uniforms {
            float2 size;
            float2 halfShape;
            float2 textureScale;
            float radius;
        };

        vertex float4 bubbleVertex(uint index [[vertex_id]]) {
            // One triangle that covers the whole target.
            float2 corner = float2((index << 1) & 2, index & 2);
            return float4(corner * 2.0 - 1.0, 0.0, 1.0);
        }

        fragment float4 bubbleFragment(
            float4 position [[position]], constant Uniforms &uniforms [[buffer(0)]],
            texture2d<float> picture [[texture(0)]]
        ) {
            constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
            float2 fromCenter = position.xy - uniforms.size * 0.5;
            // Signed distance to the outline in pixels: negative inside.
            float2 corner = abs(fromCenter) - uniforms.halfShape + uniforms.radius;
            float distance = length(max(corner, 0.0)) + min(max(corner.x, corner.y), 0.0) - uniforms.radius;
            float coverage = saturate(0.5 - distance);
            float2 uv = fromCenter / uniforms.size * uniforms.textureScale + 0.5;
            // Alpha is premultiplied, so the outline scales all four channels.
            return picture.sample(smooth, uv) * coverage;
        }
        """
}
