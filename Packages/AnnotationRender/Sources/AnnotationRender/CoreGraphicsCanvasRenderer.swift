import AnnotationKit
import CoreGraphics
import Foundation
import QuartzCore

/// Draws with the CPU. The fallback for Macs without a usable GPU, and the reference for snapshot tests.
public final class CoreGraphicsCanvasRenderer: CanvasRenderer {
    public private(set) var committedRedrawCount = 0
    private var committed: (key: CommittedKey, bitmap: Bitmap)?

    public init() {}

    public func makeLayer() -> CALayer {
        let layer = CALayer()
        layer.isOpaque = false
        return layer
    }

    public func present(
        _ scene: CanvasScene,
        viewport: CanvasViewport,
        at time: TimeInterval,
        on layer: CALayer
    ) -> Bool {
        guard let image = image(of: scene, viewport: viewport, at: time) else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = image
        CATransaction.commit()
        // The render thread has no run loop pass that would commit the transaction soon enough.
        CATransaction.flush()
        return true
    }

    public func image(of scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval) -> CGImage? {
        guard !viewport.isEmpty, let base = committedBitmap(for: scene, viewport: viewport) else { return nil }
        guard let frame = Bitmap(viewport: viewport) else { return nil }
        memcpy(frame.bytes, base.bytes, base.bytesPerRow * Int(base.pixelRect.height))

        let onDarkBoard = scene.background?.isDark == true
        for figure in scene.live.figures {
            draw(PaintItem.items(for: figure, onDarkBoard: onDarkBoard), on: frame, viewport: viewport)
        }
        for stroke in scene.live.transients where stroke.figure.kind != .laser && !stroke.isExpired(at: time) {
            var figure = stroke.figure
            figure.style.opacity *= stroke.opacity(at: time)
            draw(PaintItem.items(for: figure, onDarkBoard: onDarkBoard), on: frame, viewport: viewport)
        }
        draw(PaintItem.overlayItems(for: scene.live, at: time), on: frame, viewport: viewport)
        return frame.context.makeImage()
    }

    private func committedBitmap(for scene: CanvasScene, viewport: CanvasViewport) -> Bitmap? {
        let key = CommittedKey(scene, viewport)
        if let committed, committed.key == key { return committed.bitmap }
        guard let bitmap = Bitmap(viewport: viewport) else { return nil }
        if let background = scene.background {
            draw(PaintItem.items(for: background, size: viewport.size), on: bitmap, viewport: viewport)
        }
        let onDarkBoard = scene.background?.isDark == true
        for figure in scene.figures where !scene.hiddenFigureIDs.contains(figure.id) {
            draw(PaintItem.items(for: figure, onDarkBoard: onDarkBoard), on: bitmap, viewport: viewport)
        }
        committed = (key, bitmap)
        committedRedrawCount += 1
        return bitmap
    }

    private func draw(_ items: [PaintItem], on bitmap: Bitmap, viewport: CanvasViewport) {
        for item in items {
            switch item {
            case .area(let outline, let color):
                bitmap.context.setFillColor(color.cgColor)
                bitmap.context.addPath(outline.path)
                bitmap.context.fillPath(using: .winding)
            case .highlight(let outline, let ink):
                draw(outline, ink: ink, on: bitmap, viewport: viewport)
            case .text(let figure):
                bitmap.drawText(figure)
            }
        }
    }

    /// Core Graphics has no blend mode for `HighlighterInk`, so the pixels are blended here: coverage comes from a mask.
    private func draw(_ outline: StrokeOutline, ink: HighlighterInk, on bitmap: Bitmap, viewport: CanvasViewport) {
        let path = outline.path
        let rect = viewport.pixelRect(around: path.boundingBoxOfPath)
        guard let mask = Bitmap(pixelRect: rect, scale: viewport.scale, format: .mask) else { return }
        mask.context.setFillColor(gray: 1, alpha: 1)
        mask.context.addPath(path)
        mask.context.fillPath(using: .winding)

        // Blue, green, red, as in memory.
        let multiplier = [ink.multiplier.blue, ink.multiplier.green, ink.multiplier.red].map(Float.init)
        let overlay = [ink.overlay.blue, ink.overlay.green, ink.overlay.red].map(Float.init)
        let overlayAlpha = Float(ink.overlay.alpha)
        for y in 0..<Int(rect.height) {
            let coverageRow = mask.bytes + y * mask.bytesPerRow
            let row = bitmap.bytes + (y + Int(rect.minY)) * bitmap.bytesPerRow + Int(rect.minX) * 4
            for x in 0..<Int(rect.width) where coverageRow[x] > 0 {
                let coverage = Float(coverageRow[x]) / 255
                let pixel = row + x * 4
                let alpha = Float(pixel[3]) / 255
                for channel in 0..<3 {
                    let old = Float(pixel[channel]) / 255
                    let new = old * multiplier[channel] + overlay[channel] * (1 - alpha)
                    pixel[channel] = UInt8((old + (new - old) * coverage) * 255 + 0.5)
                }
                let newAlpha = alpha + overlayAlpha * (1 - alpha)
                pixel[3] = UInt8((alpha + (newAlpha - alpha) * coverage) * 255 + 0.5)
            }
        }
    }
}
