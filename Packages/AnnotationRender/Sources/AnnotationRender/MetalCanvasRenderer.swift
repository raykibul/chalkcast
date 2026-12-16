import AnnotationKit
import CoreGraphics
import Foundation
import Metal
import QuartzCore

/// Draws with the GPU.
///
/// Outlines are triangle meshes, built once per figure and kept. Edges are smoothed with 4x multisampling. The
/// triangles of one outline overlap, so translucent areas use the stencil buffer to paint every sample only once.
public final class MetalCanvasRenderer: CanvasRenderer {
    public enum SetupError: Error { case deviceUnavailable }

    private static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private static let sampleCount = 4

    public private(set) var committedRedrawCount = 0

    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipelines: Pipelines
    private var targets: Targets?
    private var committedKey: CommittedKey?
    private var meshes: [Figure.ID: CachedFigure] = [:]
    /// For tests.
    var cachedFigureCount: Int { meshes.count }

    public init(device: any MTLDevice) throws {
        guard let queue = device.makeCommandQueue() else { throw SetupError.deviceUnavailable }
        self.device = device
        self.queue = queue
        pipelines = try Pipelines(device: device, pixelFormat: Self.pixelFormat, sampleCount: Self.sampleCount)
    }

    // MARK: CanvasRenderer

    public func makeLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = Self.pixelFormat
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.colorspace = Bitmap.colorSpace
        return layer
    }

    public func present(
        _ scene: CanvasScene,
        viewport: CanvasViewport,
        at time: TimeInterval,
        on layer: CALayer
    ) -> Bool {
        guard let layer = layer as? CAMetalLayer, !viewport.isEmpty else { return false }
        let size = CGSize(width: viewport.pixelWidth, height: viewport.pixelHeight)
        if layer.drawableSize != size { layer.drawableSize = size }
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return false }
        guard encode(scene, viewport: viewport, at: time, into: drawable.texture, commands) else { return false }
        commands.present(drawable)
        commands.commit()
        return true
    }

    public func image(of scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval) -> CGImage? {
        guard !viewport.isEmpty, let bitmap = Bitmap(viewport: viewport),
            let drawn = drawOffscreen(scene, viewport: viewport, at: time)
        else { return nil }
        drawn.texture.getBytes(
            bitmap.bytes,
            bytesPerRow: bitmap.bytesPerRow,
            from: MTLRegionMake2D(0, 0, viewport.pixelWidth, viewport.pixelHeight),
            mipmapLevel: 0
        )
        return bitmap.context.makeImage()
    }

    /// Draws a frame into a texture that the CPU can read, and waits for it.
    func drawOffscreen(
        _ scene: CanvasScene,
        viewport: CanvasViewport,
        at time: TimeInterval
    ) -> (texture: any MTLTexture, gpuTime: TimeInterval)? {
        let description = Self.textureDescription(viewport, usage: .renderTarget)
        description.storageMode = device.hasUnifiedMemory ? .shared : .managed
        guard let texture = device.makeTexture(descriptor: description), let commands = queue.makeCommandBuffer(),
            encode(scene, viewport: viewport, at: time, into: texture, commands)
        else { return nil }
        if texture.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        return (texture, commands.gpuEndTime - commands.gpuStartTime)
    }

    // MARK: Frames

    private func encode(
        _ scene: CanvasScene,
        viewport: CanvasViewport,
        at time: TimeInterval,
        into output: any MTLTexture,
        _ commands: any MTLCommandBuffer
    ) -> Bool {
        guard let targets = targets(for: viewport) else { return false }
        let onDarkBoard = scene.background?.isDark == true

        let key = CommittedKey(scene, viewport)
        if key != committedKey {
            guard var pass = makePass(targets, into: targets.committed, commands, viewport: viewport) else {
                return false
            }
            if let background = scene.background {
                for item in PaintItem.items(for: background, size: viewport.size) {
                    if let part = prepare(item, viewport: viewport) { pass.draw(part) }
                }
            }
            for figure in scene.figures where !scene.hiddenFigureIDs.contains(figure.id) {
                draw(figure, onDarkBoard: onDarkBoard, in: &pass)
            }
            pass.end()
            committedKey = key
            committedRedrawCount += 1
        }
        // On every frame, because fade pen strokes come and go without a committed redraw. Usually only a count.
        dropUnusedMeshes(scene)

        guard var pass = makePass(targets, into: output, commands, viewport: viewport) else { return false }
        pass.draw(.image(targets.committed, origin: .zero))
        for figure in scene.live.figures { draw(figure, onDarkBoard: onDarkBoard, in: &pass) }
        for stroke in scene.live.transients where stroke.figure.kind != .laser && !stroke.isExpired(at: time) {
            draw(stroke.figure, onDarkBoard: onDarkBoard, opacity: stroke.opacity(at: time), in: &pass)
        }
        for item in PaintItem.overlayItems(for: scene.live, at: time) {
            if let part = prepare(item, viewport: viewport) { pass.draw(part) }
        }
        pass.end()
        return true
    }

    private func draw(_ figure: Figure, onDarkBoard: Bool, opacity: Double = 1, in pass: inout Pass) {
        // Meshes are kept without the figure's translation, so moving a figure needs no new mesh. Text is drawn
        // into pixels and depends on its exact position.
        var base = figure
        var offset = SIMD2<Float>.zero
        if figure.kind != .text {
            offset = SIMD2(Float(figure.transform.tx), Float(figure.transform.ty))
            base.transform.tx = 0
            base.transform.ty = 0
        }
        let viewport = pass.viewport
        let parts: [Part]
        if let cached = meshes[figure.id], cached.matches(base, onDarkBoard: onDarkBoard, viewport: viewport) {
            parts = cached.parts
        } else {
            parts = PaintItem.items(for: base, onDarkBoard: onDarkBoard).compactMap { prepare($0, viewport: viewport) }
            meshes[figure.id] = CachedFigure(
                figure: base,
                onDarkBoard: onDarkBoard,
                viewport: viewport,
                parts: parts
            )
        }
        for part in parts { pass.draw(part, offset: offset, opacity: Float(opacity)) }
    }

    private func dropUnusedMeshes(_ scene: CanvasScene) {
        guard meshes.count > 2 * scene.figures.count + 64 else { return }
        let ids = Set((scene.figures + scene.live.figures + scene.live.transients.map(\.figure)).map(\.id))
        meshes = meshes.filter { ids.contains($0.key) }
    }

    private func prepare(_ item: PaintItem, viewport: CanvasViewport) -> Part? {
        switch item {
        case .area(let outline, let color):
            let alpha = Float(color.alpha)
            let ink = SIMD4(Float(color.red) * alpha, Float(color.green) * alpha, Float(color.blue) * alpha, alpha)
            return mesh(outline).map { .mesh($0.buffer, count: $0.count, color: ink, multiplier: nil) }
        case .highlight(let outline, let ink):
            let overlay = ink.overlay
            let color = SIMD4(overlay.red, overlay.green, overlay.blue, overlay.alpha)
            let multiplier = SIMD4(ink.multiplier.red, ink.multiplier.green, ink.multiplier.blue, 1)
            return mesh(outline).map {
                .mesh($0.buffer, count: $0.count, color: SIMD4<Float>(color), multiplier: SIMD4<Float>(multiplier))
            }
        case .text(let figure):
            let rect = Bitmap.textPixelRect(figure, viewport: viewport)
            guard let bitmap = Bitmap(pixelRect: rect, scale: viewport.scale) else { return nil }
            bitmap.drawText(figure)
            let description = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: Self.pixelFormat,
                width: Int(rect.width),
                height: Int(rect.height),
                mipmapped: false
            )
            guard let texture = device.makeTexture(descriptor: description) else { return nil }
            texture.replace(
                region: MTLRegionMake2D(0, 0, texture.width, texture.height),
                mipmapLevel: 0,
                withBytes: bitmap.bytes,
                bytesPerRow: bitmap.bytesPerRow
            )
            return .image(texture, origin: rect.origin)
        }
    }

    private func mesh(_ outline: StrokeOutline) -> (buffer: any MTLBuffer, count: Int)? {
        let points = outline.triangles()
        guard !points.isEmpty else { return nil }
        let length = points.count * MemoryLayout<SIMD2<Float>>.stride
        guard let buffer = device.makeBuffer(bytes: points, length: length) else { return nil }
        return (buffer, points.count)
    }

    // MARK: Textures

    private struct Targets {
        let viewport: CanvasViewport
        let committed: any MTLTexture
        let samples: any MTLTexture
        let stencil: any MTLTexture
    }

    private func targets(for viewport: CanvasViewport) -> Targets? {
        if let targets, targets.viewport == viewport { return targets }
        let committed = Self.textureDescription(viewport, usage: [.renderTarget, .shaderRead])
        let samples = Self.textureDescription(viewport, usage: .renderTarget)
        samples.textureType = .type2DMultisample
        samples.sampleCount = Self.sampleCount
        // Both are needed only during a pass. Apple GPUs can keep them in tile memory and allocate nothing.
        samples.storageMode = device.supportsFamily(.apple1) ? .memoryless : .private
        guard let committedTexture = device.makeTexture(descriptor: committed),
            let samplesTexture = device.makeTexture(descriptor: samples)
        else { return nil }
        samples.pixelFormat = .stencil8
        guard let stencilTexture = device.makeTexture(descriptor: samples) else { return nil }
        let new = Targets(
            viewport: viewport,
            committed: committedTexture,
            samples: samplesTexture,
            stencil: stencilTexture
        )
        targets = new
        committedKey = nil
        return new
    }

    private static func textureDescription(
        _ viewport: CanvasViewport,
        usage: MTLTextureUsage
    ) -> MTLTextureDescriptor {
        let description = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: viewport.pixelWidth,
            height: viewport.pixelHeight,
            mipmapped: false
        )
        description.usage = usage
        description.storageMode = .private
        return description
    }

    private func makePass(
        _ targets: Targets,
        into output: any MTLTexture,
        _ commands: any MTLCommandBuffer,
        viewport: CanvasViewport
    ) -> Pass? {
        let description = MTLRenderPassDescriptor()
        description.colorAttachments[0].texture = targets.samples
        description.colorAttachments[0].resolveTexture = output
        description.colorAttachments[0].loadAction = .clear
        description.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        description.colorAttachments[0].storeAction = .multisampleResolve
        description.stencilAttachment.texture = targets.stencil
        description.stencilAttachment.loadAction = .clear
        description.stencilAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: description) else { return nil }
        return Pass(encoder: encoder, pipelines: pipelines, viewport: viewport)
    }
}

/// A prepared draw call.
private enum Part {
    /// `multiplier` is set for highlighter ink only.
    case mesh(any MTLBuffer, count: Int, color: SIMD4<Float>, multiplier: SIMD4<Float>?)
    /// Placed on whole pixels.
    case image(any MTLTexture, origin: CGPoint)
}

private struct CachedFigure {
    let figure: Figure
    let onDarkBoard: Bool
    let viewport: CanvasViewport
    let parts: [Part]

    func matches(_ other: Figure, onDarkBoard: Bool, viewport: CanvasViewport) -> Bool {
        // Text is rasterized for one scale and cut to the canvas; meshes do not depend on either.
        guard figure.kind != .text || self.viewport == viewport else { return false }
        return self.onDarkBoard == onDarkBoard && figure == other
    }
}

private struct Pipelines {
    let mesh: any MTLRenderPipelineState
    let highlight: any MTLRenderPipelineState
    let image: any MTLRenderPipelineState
    let stencilReset: any MTLRenderPipelineState
    let paintAlways: any MTLDepthStencilState
    /// Paints a sample only if this draw call has not painted it yet.
    let paintOnce: any MTLDepthStencilState
    let writeStencil: any MTLDepthStencilState

    init(device: any MTLDevice, pixelFormat: MTLPixelFormat, sampleCount: Int) throws {
        let library = try device.makeLibrary(source: shaderSource, options: nil)

        func pipeline(
            _ vertex: String,
            _ fragment: String,
            configure: (MTLRenderPipelineColorAttachmentDescriptor) -> Void = { _ in }
        ) throws -> any MTLRenderPipelineState {
            let description = MTLRenderPipelineDescriptor()
            description.vertexFunction = library.makeFunction(name: vertex)
            description.fragmentFunction = library.makeFunction(name: fragment)
            description.rasterSampleCount = sampleCount
            description.stencilAttachmentPixelFormat = .stencil8
            if let attachment = description.colorAttachments[0] {
                attachment.pixelFormat = pixelFormat
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .one
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                configure(attachment)
            }
            return try device.makeRenderPipelineState(descriptor: description)
        }
        mesh = try pipeline("meshVertex", "meshFragment")
        image = try pipeline("imageVertex", "imageFragment")
        // See `HighlighterInk`: overlay * (1 - alpha below) + color below * multiplier.
        highlight = try pipeline("meshVertex", "highlightFragment") {
            $0.sourceRGBBlendFactor = .oneMinusDestinationAlpha
            $0.destinationRGBBlendFactor = .source1Color
        }
        stencilReset = try pipeline("imageVertex", "emptyFragment") { $0.writeMask = [] }

        func stencil(_ compare: MTLCompareFunction, _ operation: MTLStencilOperation) throws -> any MTLDepthStencilState
        {
            let face = MTLStencilDescriptor()
            face.stencilCompareFunction = compare
            face.depthStencilPassOperation = operation
            let description = MTLDepthStencilDescriptor()
            description.frontFaceStencil = face
            description.backFaceStencil = face
            guard let state = device.makeDepthStencilState(descriptor: description) else {
                throw MetalCanvasRenderer.SetupError.deviceUnavailable
            }
            return state
        }
        paintAlways = try stencil(.always, .keep)
        paintOnce = try stencil(.notEqual, .replace)
        writeStencil = try stencil(.always, .replace)
    }
}

/// Encodes the draw calls of one render pass.
private struct Pass {
    /// These match the structs in `shaderSource`.
    private struct MeshUniforms {
        var canvasSize: SIMD2<Float>
        var offset: SIMD2<Float>
        var color: SIMD4<Float>
        var multiplier: SIMD4<Float>
    }
    private struct ImageUniforms {
        var canvasSize: SIMD2<Float>
        var origin: SIMD2<Float>
        var size: SIMD2<Float>
        var opacity: Float
    }

    let encoder: any MTLRenderCommandEncoder
    let pipelines: Pipelines
    let viewport: CanvasViewport
    private let pixelSize: SIMD2<Float>
    /// Marks the samples painted by the current draw call.
    private var stencilValue: UInt32 = 0

    init(encoder: any MTLRenderCommandEncoder, pipelines: Pipelines, viewport: CanvasViewport) {
        self.encoder = encoder
        self.pipelines = pipelines
        self.viewport = viewport
        pixelSize = SIMD2(Float(viewport.pixelWidth), Float(viewport.pixelHeight))
    }

    mutating func draw(_ part: Part, offset: SIMD2<Float> = .zero, opacity: Float = 1) {
        switch part {
        case .mesh(let buffer, let count, let color, let multiplier):
            let ink = color * opacity
            if ink.w < 1 { beginPaintingOnce() } else { encoder.setDepthStencilState(pipelines.paintAlways) }
            encoder.setRenderPipelineState(multiplier == nil ? pipelines.mesh : pipelines.highlight)
            var uniforms = MeshUniforms(
                canvasSize: pixelSize / Float(viewport.scale),
                offset: offset,
                color: ink,
                // With falling opacity the factor goes back to 1, which changes nothing.
                multiplier: 1 - (1 - (multiplier ?? .one)) * opacity
            )
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<MeshUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MeshUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: count)
        case .image(let texture, let origin):
            encoder.setDepthStencilState(pipelines.paintAlways)
            encoder.setRenderPipelineState(pipelines.image)
            encoder.setFragmentTexture(texture, index: 0)
            drawQuad(
                origin: SIMD2(Float(origin.x), Float(origin.y)),
                size: SIMD2(Float(texture.width), Float(texture.height)),
                opacity: opacity
            )
        }
    }

    func end() { encoder.endEncoding() }

    private mutating func beginPaintingOnce() {
        if stencilValue == 255 {
            // All 8-bit values are used up: start over.
            stencilValue = 0
            encoder.setDepthStencilState(pipelines.writeStencil)
            encoder.setStencilReferenceValue(0)
            encoder.setRenderPipelineState(pipelines.stencilReset)
            drawQuad(origin: .zero, size: pixelSize, opacity: 0)
        }
        stencilValue += 1
        encoder.setDepthStencilState(pipelines.paintOnce)
        encoder.setStencilReferenceValue(stencilValue)
    }

    private func drawQuad(origin: SIMD2<Float>, size: SIMD2<Float>, opacity: Float) {
        var uniforms = ImageUniforms(canvasSize: pixelSize, origin: origin, size: size, opacity: opacity)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<ImageUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ImageUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
