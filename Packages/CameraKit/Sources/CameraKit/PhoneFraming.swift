import CoreImage
import CoreMedia
import CoreVideo
import Metal

/// How a camera picture is made out of the screen of a phone that shows its camera app.
///
/// The screen comes as the phone holds it: upright, also when the phone stands on its side, because the camera app does
/// not turn. It is turned and then cut to 16:9 around the middle, which leaves out most of the app's buttons.
public struct PhoneFraming: Sendable, Equatable {
    /// Clockwise. Any number; four turns are none.
    public var quarterTurns: Int
    public var resolution: CameraResolution

    public init(quarterTurns: Int, resolution: CameraResolution) {
        self.quarterTurns = quarterTurns
        self.resolution = resolution
    }

    var orientation: CGImagePropertyOrientation {
        [.up, .right, .down, .left][((quarterTurns % 4) + 4) % 4]
    }

    var size: (width: Int, height: Int) {
        switch resolution {
        case .hd720: (1280, 720)
        case .hd1080: (1920, 1080)
        }
    }
}

/// Applies `PhoneFraming`. Used from the pipeline queue only.
final class PhoneFramer {
    private let context: CIContext
    private let pool = PixelBufferPool()

    init() {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "CameraKit phone"]
        context =
            MTLCreateSystemDefaultDevice().map { CIContext(mtlDevice: $0, options: options) }
            ?? CIContext(options: options)
    }

    /// Returns nil when no output buffer is free.
    func render(_ screen: CVPixelBuffer, as framing: PhoneFraming) -> CVPixelBuffer? {
        let (width, height) = framing.size
        guard let output = pool.makeBuffer(width: width, height: height) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let turned = CIImage(cvPixelBuffer: screen).oriented(framing.orientation)
        let target = PixelBuffers.aspectFill(turned.extent.size, in: bounds)
        let scale = target.width / turned.extent.width
        // Clamped, or the scaling would mix nothing into the pixels at the border.
        let placed = turned.clampedToExtent()
            .transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
        let destination = CIRenderDestination(pixelBuffer: output)
        destination.colorSpace = PixelBuffers.sRGB
        do {
            _ = try context.startTask(toRender: placed.cropped(to: bounds), to: destination).waitUntilCompleted()
        } catch {
            log.error("Framing the phone failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return output
    }
}

/// Lets pictures through at 30 per second at most. Phones send 60, and can't be told otherwise.
struct FrameRateLimit {
    private var last: CMTime?

    mutating func accepts(_ time: CMTime) -> Bool {
        // A little less than a thirtieth, because the times of the pictures jitter.
        if let last, time >= last, (time - last).seconds < 0.028 { return false }
        last = time
        return true
    }
}
