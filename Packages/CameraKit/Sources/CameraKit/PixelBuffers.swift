import CoreGraphics
import CoreVideo

/// Helpers for the two pixel formats the module uses: BGRA pictures and 8-bit masks.
enum PixelBuffers {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bgraPremultiplied =
        CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    private static func attributes(width: Int, height: Int, format: OSType) -> CFDictionary {
        [
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferPixelFormatTypeKey: format,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary
    }

    static func make(width: Int, height: Int, format: OSType = kCVPixelFormatType_32BGRA) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = attributes(width: width, height: height, format: format)
        CVPixelBufferCreate(nil, width, height, format, attributes, &buffer)
        if let buffer, format == kCVPixelFormatType_32BGRA { tagAsSRGB(buffer) }
        return buffer
    }

    /// Tells Core Image, Core Animation and AVAssetWriter how to read the colors.
    static func tagAsSRGB(_ buffer: CVPixelBuffer) {
        let tags: [CFString: Any] = [
            kCVImageBufferCGColorSpaceKey: sRGB,
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_sRGB,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        CVBufferSetAttachments(buffer, tags as CFDictionary, .shouldPropagate)
    }

    /// Runs `body` with a Core Graphics context that draws into a BGRA buffer (origin at the bottom left).
    static func draw(into buffer: CVPixelBuffer, _ body: (CGContext, CGRect) -> Void) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: sRGB,
                bitmapInfo: bgraPremultiplied
            )
        else { return }
        body(context, CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// The rectangle that makes `content` cover `bounds` completely, centered.
    static func aspectFill(_ content: CGSize, in bounds: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0 else { return bounds }
        let scale = max(bounds.width / content.width, bounds.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }
}

/// Recycles output buffers. Used from the pipeline queue only.
final class PixelBufferPool {
    /// Buffers alive at once. A consumer that holds on to more makes the pipeline drop frames instead of eating memory
    /// (16 buffers are about 59 MB at 720p and 133 MB at 1080p).
    static let maximumBuffers = 16

    private var pool: CVPixelBufferPool?
    private var width = 0
    private var height = 0

    func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || width != self.width || height != self.height {
            self.width = width
            self.height = height
            pool = nil
            let attributes: [CFString: Any] = [
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: Self.maximumBuffers] as CFDictionary
        CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &buffer)
        if let buffer { PixelBuffers.tagAsSRGB(buffer) }
        return buffer
    }
}
