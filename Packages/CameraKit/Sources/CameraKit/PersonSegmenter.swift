import CoreVideo
import Vision

/// How carefully the person is cut out.
public enum SegmentationQuality: String, CaseIterable, Sendable {
    /// Balanced, or fast on Intel Macs and while Low Power Mode is on.
    case automatic
    case balanced
    case fast
}

/// How often the person is cut out again. In between, the last outline is used, which then trails a moving person by a
/// frame or two. Segmentation is the most expensive part of the camera, so this setting decides most of its CPU use.
public enum MaskInterval: String, CaseIterable, Sendable {
    case everyFrame
    case everySecondFrame
    case everyThirdFrame

    var frames: Int {
        switch self {
        case .everyFrame: 1
        case .everySecondFrame: 2
        case .everyThirdFrame: 3
        }
    }
}

/// Finds people in a picture. Small on purpose, so compositing can be tested with a known mask.
/// Used from the pipeline queue only.
protocol PersonSegmenting: AnyObject {
    var usesFastQuality: Bool { get set }
    /// An 8-bit, one-channel mask in any size: 255 = person, 0 = background. Nil when the model gives no answer.
    func mask(for picture: CVPixelBuffer) throws -> CVPixelBuffer?
}

/// Vision's person segmentation with one request object reused for every frame.
final class VisionPersonSegmenter: PersonSegmenting {
    private let request: VNGeneratePersonSegmentationRequest
    private let handler = VNSequenceRequestHandler()

    var usesFastQuality = false {
        didSet {
            if usesFastQuality != oldValue { request.qualityLevel = usesFastQuality ? .fast : .balanced }
        }
    }

    init() {
        request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
    }

    func mask(for picture: CVPixelBuffer) throws -> CVPixelBuffer? {
        try handler.perform([request], on: picture)
        return request.results?.first?.pixelBuffer
    }
}
