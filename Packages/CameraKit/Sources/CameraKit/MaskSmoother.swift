import Accelerate
import CoreVideo
import Foundation

/// Blends each mask with the one before to calm flicker at hair and shoulders, and turns "nobody there" into a truly
/// empty mask. Used from the pipeline queue only.
final class MaskSmoother {
    /// Share of the previous mask in the result when it is one frame old (spec 7.2: 0.7 new, 0.3 previous).
    static let previousWeight = 0.3
    /// The model leaves faint noise when nobody is in the picture. Unless at least this share of the mask is confidently
    /// "person", the whole mask counts as empty.
    static let minimumPersonShare = 0.002

    /// The latest result. Stays unchanged until the next `update`.
    private(set) var mask: CVPixelBuffer?
    private var spare: CVPixelBuffer?

    func reset() {
        mask = nil
        spare = nil
    }

    /// Takes in a new mask; nil means nobody was found. After `elapsedFrames` frames the previous mask counts as little
    /// as if there had been a new one for each of them, so outlines do not trail longer when masks are computed less often.
    func update(with newMask: CVPixelBuffer?, elapsedFrames: Int = 1) {
        let previousShare = pow(Self.previousWeight, Double(max(elapsedFrames, 1)))
        guard let newMask, Self.containsPerson(newMask) else {
            blend(nil, previousShare: previousShare)
            return
        }
        blend(newMask, previousShare: previousShare)
    }

    private func blend(_ new: CVPixelBuffer?, previousShare: Double) {
        let reference = new ?? mask
        guard let reference else { return }
        let width = CVPixelBufferGetWidth(reference)
        let height = CVPixelBufferGetHeight(reference)
        if let mask, CVPixelBufferGetWidth(mask) != width || CVPixelBufferGetHeight(mask) != height { reset() }

        guard let output = spare ?? Self.makeMask(width: width, height: height) else { return }
        // Without a history the new mask counts fully, so the person does not fade in on the first frame.
        let newShare = mask == nil ? 256 : 256 - Int((previousShare * 256).rounded())
        // Weights for the new and the previous mask; a missing one gets weight 0 and any valid buffer.
        let weights: [Int16] = [new == nil ? 0 : Int16(newShare), mask == nil ? 0 : Int16(256 - newShare)]
        Self.withPlane(new ?? reference, readOnly: true) { newPlane in
            Self.withPlane(mask ?? reference, readOnly: true) { oldPlane in
                Self.withPlane(output, readOnly: false) { outputPlane in
                    Self.mix(newPlane, oldPlane, weights: weights, into: outputPlane)
                }
            }
        }
        spare = mask
        mask = output
    }

    private static func mix(
        _ first: vImage_Buffer,
        _ second: vImage_Buffer,
        weights: [Int16],
        into output: vImage_Buffer
    ) {
        withUnsafePointer(to: first) { first in
            withUnsafePointer(to: second) { second in
                withUnsafePointer(to: output) { output in
                    var sources: [UnsafePointer<vImage_Buffer>?] = [first, second]
                    var outputs: [UnsafePointer<vImage_Buffer>?] = [output]
                    var roundingBias: [Int32] = [128]
                    _ = vImageMatrixMultiply_Planar8(
                        &sources,
                        &outputs,
                        2,
                        1,
                        weights,
                        256,
                        nil,
                        &roundingBias,
                        vImage_Flags(kvImageNoFlags)
                    )
                }
            }
        }
    }

    static func containsPerson(_ mask: CVPixelBuffer) -> Bool {
        var histogram = [vImagePixelCount](repeating: 0, count: 256)
        withPlane(mask, readOnly: true) { plane in
            withUnsafePointer(to: plane) {
                _ = vImageHistogramCalculation_Planar8($0, &histogram, vImage_Flags(kvImageNoFlags))
            }
        }
        let confident = histogram[128...].reduce(0, +)
        let total = CVPixelBufferGetWidth(mask) * CVPixelBufferGetHeight(mask)
        return Double(confident) >= Double(total) * minimumPersonShare
    }

    static func makeMask(width: Int, height: Int) -> CVPixelBuffer? {
        PixelBuffers.make(width: width, height: height, format: kCVPixelFormatType_OneComponent8)
    }

    private static func withPlane(_ buffer: CVPixelBuffer, readOnly: Bool, _ body: (vImage_Buffer) -> Void) {
        let flags: CVPixelBufferLockFlags = readOnly ? .readOnly : []
        CVPixelBufferLockBaseAddress(buffer, flags)
        defer { CVPixelBufferUnlockBaseAddress(buffer, flags) }
        body(
            vImage_Buffer(
                data: CVPixelBufferGetBaseAddress(buffer),
                height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                rowBytes: CVPixelBufferGetBytesPerRow(buffer)
            )
        )
    }
}
