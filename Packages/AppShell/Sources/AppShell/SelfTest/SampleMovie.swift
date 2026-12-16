import AVFoundation
import AppKit

/// Writes silent movies that look like a lesson, for self-tests and unit tests.
struct SampleMovie: Sendable {
    var title = "Lesson"
    var seconds = 4.0
    var frameRate = 10
    /// Seconds between keyframes: where a quick cut can start.
    var keyframeInterval = 2.0
    var size = CGSize(width: 640, height: 360)

    @concurrent
    func write(to url: URL) async throws {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: [
                    AVVideoMaxKeyFrameIntervalKey: Int(keyframeInterval * Double(frameRate)),
                    AVVideoAllowFrameReorderingKey: false,
                ],
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(size.width),
                kCVPixelBufferHeightKey as String: Int(size.height),
            ]
        )
        writer.add(input)
        guard writer.startWriting(), let pool = adaptor.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * Double(frameRate))
        for index in 0..<count {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw CocoaError(.fileWriteUnknown) }
            draw(Double(index) / Double(count), on: buffer)
            adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: Int32(frameRate)))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: Int32(frameRate)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// A chalkboard with the title and a line that grows while the lesson goes on.
    private func draw(_ progress: Double, on buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(buffer),
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
        else { return }
        context.setFillColor(CGColor(srgbRed: 0.13, green: 0.3 + 0.15 * progress, blue: 0.27, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: title,
                attributes: [
                    .font: CTFontCreateWithName("Helvetica" as CFString, size.height / 7, nil),
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.9),
                ]
            )
        )
        context.textPosition = CGPoint(x: size.width * 0.08, y: size.height * 0.6)
        CTLineDraw(line, context)
        context.setFillColor(CGColor(srgbRed: 0.99, green: 0.85, blue: 0.21, alpha: 1))
        context.fill(
            CGRect(x: size.width * 0.08, y: size.height * 0.45, width: size.width * 0.84 * progress, height: 8)
        )
    }
}
