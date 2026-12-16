import AnnotationKit
import CoreGraphics

/// A bitmap context that covers a whole-pixel part of a canvas and is drawn to in canvas points, y downwards.
struct Bitmap {
    enum Format {
        /// Premultiplied, 8 bits, blue first: the same memory layout as Metal's `.bgra8Unorm`.
        case color
        /// One byte of coverage per pixel.
        case mask
    }

    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Keeps the pixels alive; `bytes` points into it.
    let context: CGContext
    let pixelRect: CGRect

    init?(pixelRect: CGRect, scale: CGFloat, format: Format = .color) {
        guard !pixelRect.isNull else { return nil }
        let colorInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let context = CGContext(
            data: nil,
            width: Int(pixelRect.width),
            height: Int(pixelRect.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: format == .color ? Self.colorSpace : CGColorSpaceCreateDeviceGray(),
            bitmapInfo: format == .color ? colorInfo : CGImageAlphaInfo.none.rawValue
        )
        guard let context, context.data != nil else { return nil }
        context.translateBy(x: 0, y: pixelRect.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -pixelRect.minX, y: -pixelRect.minY)
        context.scaleBy(x: scale, y: scale)
        // Subpixel (LCD) smoothing needs an opaque background, which an overlay does not have.
        context.setShouldSmoothFonts(false)
        self.context = context
        self.pixelRect = pixelRect
    }

    /// The whole canvas.
    init?(viewport: CanvasViewport) {
        let rect = CGRect(x: 0, y: 0, width: viewport.pixelWidth, height: viewport.pixelHeight)
        self.init(pixelRect: rect, scale: viewport.scale)
    }

    var bytes: UnsafeMutablePointer<UInt8> {
        // Checked in init; a bitmap context keeps its memory for its whole life.
        context.data!.assumingMemoryBound(to: UInt8.self)
    }
    var bytesPerRow: Int { context.bytesPerRow }

    func drawText(_ figure: Figure) {
        let placement = figure.textPlacement
        let color = figure.style.color.multiplyingAlpha(by: figure.style.opacity)
        TextLayout(figure.text ?? "", fontSize: placement.fontSize)
            .draw(in: context, at: placement.origin, color: color.cgColor)
    }

    /// The area text may paint: letters such as an italic f reach a little outside their layout box.
    static func textPixelRect(_ figure: Figure, viewport: CanvasViewport) -> CGRect {
        let margin = figure.textPlacement.fontSize * 0.25
        return viewport.pixelRect(around: FigureGeometry(figure).bounds.insetBy(dx: -margin, dy: -margin))
    }
}
