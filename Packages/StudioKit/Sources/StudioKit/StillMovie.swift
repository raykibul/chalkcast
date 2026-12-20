import AVFoundation
import CoreGraphics
import ImageIO

/// A short movie that shows one picture, so that pictures can go on a composition track like any clip. The
/// composition stretches it to as long as the picture should stay.
enum StillMovie {
    /// What was written: the file and its picture size.
    struct Made: Sendable {
        let url: URL
        let size: CGSize
    }

    /// Length of every still movie.
    static let length = CMTime(value: 1, timescale: 1)
    /// Larger pictures are scaled down to this many pixels on their longest side.
    static let maximumPixels = 3840

    /// Writes a still movie of `image` to `destination`, a `.mov` file. Throws `StudioError.unreadableImage` with
    /// `title` if the picture can't be read.
    static func write(image: URL, title: String, to destination: URL) async throws -> Made {
        guard let picture = loadImage(image) else { throw StudioError.unreadableImage(title) }
        let size = CGSize(width: even(picture.width), height: even(picture.height))
        let buffer = try pixelBuffer(showing: picture, size: size)

        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(input) else { throw StudioError.processingFailed }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? StudioError.processingFailed }
        writer.startSession(atSourceTime: .zero)
        do {
            // Two pictures, so the movie has a frame rate to go by, and the session end makes the second last.
            for time in [CMTime.zero, CMTime(value: 1, timescale: 2)] {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
                guard adaptor.append(buffer, withPresentationTime: time) else {
                    throw writer.error ?? StudioError.processingFailed
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: length)
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? StudioError.processingFailed }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return Made(url: destination, size: size)
    }

    /// The picture upright, as it is shown in Finder, and no larger than `maximumPixels`.
    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Encoders need even dimensions.
    static func even(_ length: Int) -> CGFloat { CGFloat(max(2, (length + 1) / 2 * 2)) }

    /// The picture on black, so transparent parts don't turn into noise.
    private static func pixelBuffer(showing image: CGImage, size: CGSize) throws -> CVPixelBuffer {
        let (width, height) = (Int(size.width), Int(size.height))
        let attributes: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        var made: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attributes as CFDictionary,
            &made
        )
        guard status == kCVReturnSuccess, let buffer = made else { throw StudioError.processingFailed }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { throw StudioError.processingFailed }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(image, in: frame)
        return buffer
    }
}
