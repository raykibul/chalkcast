import AVFoundation
import Foundation

@testable import LibraryKit

/// Writes small real movies. Every frame carries its own number as a bar code, so tests can tell exactly which
/// frames ended up in a trimmed or exported file.
struct TestMovie: Sendable {
    struct Tone: Sendable {
        var frequency: Double
        var channels = 1
    }

    var size = CGSize(width: 320, height: 180)
    var frameRate = 30.0
    var frameCount = 90
    /// Start times of the frames in seconds; by default evenly spaced.
    var frameTimes: [Double]?
    /// Length in seconds; by default one frame interval after the last frame.
    var length: Double?
    /// Frames between keyframes.
    var keyframeInterval = 30
    var codec = AVVideoCodecType.h264
    /// Uses frames that depend on later ones. The encoder then puts keyframes a little earlier than asked.
    var reordersFrames = false
    var transform = CGAffineTransform.identity
    /// Frames that are plain white instead of carrying their number.
    var blankFrames = 0
    var tones = [Tone(frequency: 440)]

    static let micAndSystem = [Tone(frequency: 440), Tone(frequency: 1_000, channels: 2)]

    var duration: Double { length ?? Double(frameCount) / frameRate }

    func time(ofFrame index: Int) -> Double { frameTimes?[index] ?? Double(index) / frameRate }

    @discardableResult
    func write(to url: URL) async throws -> URL {
        let writer = try AVAssetWriter(outputURL: url, fileType: AVFileType(forExtensionOf: url))
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: 1_000_000,
            AVVideoMaxKeyFrameIntervalKey: keyframeInterval,
            AVVideoAllowFrameReorderingKey: reordersFrames,
        ]
        let video = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: codec,
                AVVideoWidthKey: Int(size.width),
                AVVideoHeightKey: Int(size.height),
                AVVideoCompressionPropertiesKey: compression,
            ]
        )
        video.transform = transform
        writer.add(video)
        let audio = tones.map { tone in
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                    AVNumberOfChannelsKey: tone.channels, AVEncoderBitRateKey: 128_000,
                ]
            )
            writer.add(input)
            return input
        }
        guard writer.startWriting() else { throw failure(of: writer) }
        writer.startSession(atSourceTime: .zero)

        // Feeds whichever input is ready, as the writer wants its tracks interleaved.
        var frame = 0
        var audioPosition = [Int](repeating: 0, count: tones.count)
        let audioLength = Int(duration * 48_000)
        while frame < frameCount || audioPosition.contains(where: { $0 < audioLength }) {
            guard writer.status == .writing else { throw failure(of: writer) }
            var wrote = false
            if frame < frameCount, video.isReadyForMoreMediaData {
                guard video.append(try sample(frame)) else { throw failure(of: writer) }
                frame += 1
                if frame == frameCount { video.markAsFinished() }
                wrote = true
            }
            for (index, tone) in tones.enumerated()
            where audioPosition[index] < audioLength && audio[index].isReadyForMoreMediaData {
                let count = min(4_800, audioLength - audioPosition[index])
                guard audio[index].append(try sound(tone, from: audioPosition[index], count: count)) else {
                    throw failure(of: writer)
                }
                audioPosition[index] += count
                if audioPosition[index] == audioLength { audio[index].markAsFinished() }
                wrote = true
            }
            if !wrote { try await Task.sleep(for: .milliseconds(1)) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: duration, preferredTimescale: 600))
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure(of: writer) }
        return url
    }

    private func failure(of writer: AVAssetWriter) -> any Error { writer.error ?? MissingValue() }

    /// A white bar, a black bar, then ten bars for the bits of the number.
    static func bars(for number: Int) -> [Bool] { [true, false] + (0..<10).map { number >> $0 & 1 == 1 } }

    private func sample(_ number: Int) throws -> CMSampleBuffer {
        let picture = try picture(number)
        let start = CMTime(seconds: time(ofFrame: number), preferredTimescale: 600)
        let next = number + 1 < frameCount ? time(ofFrame: number + 1) : duration
        let timing = CMSampleTimingInfo(
            duration: CMTime(seconds: next, preferredTimescale: 600) - start,
            presentationTimeStamp: start,
            decodeTimeStamp: .invalid
        )
        return try CMSampleBuffer(
            imageBuffer: picture,
            formatDescription: CMVideoFormatDescription(imageBuffer: picture),
            sampleTiming: timing
        )
    }

    /// Makes its own buffers. A pixel buffer adaptor's pool sometimes returned none, which crashed whole test runs.
    private func picture(_ number: Int) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &made)
        let buffer = try require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        let bars = Self.bars(for: number)
        let row = (0..<width).map { x -> UInt32 in
            number < blankFrames || bars[x * bars.count / width] ? 0xFFFF_FFFF : 0xFF00_0000
        }
        for y in 0..<height {
            row.withUnsafeBytes {
                CVPixelBufferGetBaseAddress(buffer)!.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer))
                    .copyMemory(from: $0.baseAddress!, byteCount: width * 4)
            }
        }
        return buffer
    }

    private func sound(_ tone: Tone, from start: Int, count: Int) throws -> CMSampleBuffer {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 48_000,
            channels: AVAudioChannelCount(tone.channels),
            interleaved: true
        )!
        var samples: [Int16] = []
        for index in start..<start + count {
            let value = Int16(sin(Double(index) / 48_000 * tone.frequency * 2 * .pi) * 0.25 * 32_767)
            samples += [Int16](repeating: value, count: tone.channels)
        }
        let bytes = samples.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil,
            memoryBlock: nil,
            blockLength: bytes,
            blockAllocator: nil,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: bytes,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        )
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil,
            dataBuffer: block!,
            formatDescription: format.formatDescription,
            sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: 48_000),
            packetDescriptions: nil,
            sampleBufferOut: &sample
        )
        return sample!
    }
}

/// Looks into finished movies.
enum Inspect {
    static func frameNumber(in url: URL, at seconds: Double) async throws -> Int {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        return number(in: image)
    }

    /// Every frame number and time that a player decodes, in order.
    static func frames(in url: URL) async throws -> [(number: Int, time: Double)] {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        reader.add(output)
        reader.startReading()
        var found: [(Int, Double)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            found.append((number(in: buffer), CMSampleBufferGetPresentationTimeStamp(sample).seconds))
        }
        if reader.status == .failed { throw reader.error ?? MissingValue() }
        return found
    }

    /// Reads the middle of each bar, halfway down the picture.
    private static func number(in buffer: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(buffer)!
            .advanced(by: CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer))
        let (width, count) = (CVPixelBufferGetWidth(buffer), TestMovie.bars(for: 0).count)
        return (0..<10).reduce(0) { number, bit in
            let x = (2 * (bit + 2) + 1) * width / (2 * count)
            // The green byte of a BGRA pixel.
            return number | (row.load(fromByteOffset: x * 4 + 1, as: UInt8.self) > 127 ? 1 << bit : 0)
        }
    }

    private static func number(in image: CGImage) -> Int {
        let count = TestMovie.bars(for: 0).count
        // Four pixels per bar; reading the middle ones avoids the blurred edges.
        var pixels = [UInt8](repeating: 0, count: count * 4)
        let context = CGContext(
            data: &pixels,
            width: count * 4,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: count * 4,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: count * 4, height: 1))
        return (0..<10).reduce(0) { $0 | (pixels[($1 + 2) * 4 + 1] > 127 ? 1 << $1 : 0) }
    }

    /// Compressed samples stored in the video track, including any that players are told to hide.
    static func storedSampleCount(in url: URL) async throws -> Int {
        let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video)[0]
        let cursor = try require(track.makeSampleCursorAtFirstSampleInDecodeOrder())
        return Int(cursor.stepInDecodeOrder(byCount: 1_000_000)) + 1
    }

    static func tracks(_ type: AVMediaType, in url: URL) async throws -> [AVAssetTrack] {
        try await AVURLAsset(url: url).loadTracks(withMediaType: type)
    }

    static func codec(of url: URL) async throws -> CMFormatDescription.MediaSubType? {
        try await tracks(.video, in: url)[0].load(.formatDescriptions).first?.mediaSubType
    }

    static func duration(of url: URL) async throws -> Double {
        try await AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            .load(.duration).seconds
    }

    /// Strength of a tone in the left channel of one audio track, as sine amplitude where 1 is full scale.
    static func amplitude(of frequency: Double, in url: URL, track index: Int = 0) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: try await asset.loadTracks(withMediaType: .audio)[index],
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        )
        reader.add(output)
        reader.startReading()
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
            let both = try block.dataBytes().withUnsafeBytes { [Float]($0.bindMemory(to: Float.self)) }
            samples += stride(from: 0, to: both.count, by: 2).map { both[$0] }
        }
        // A whole number of periods from the middle, away from encoder start-up.
        let part = samples.dropFirst(samples.count / 4).prefix(24_000)
        var (sine, cosine) = (0.0, 0.0)
        for (index, value) in part.enumerated() {
            let angle = Double(index) / 48_000 * frequency * 2 * .pi
            sine += Double(value) * sin(angle)
            cosine += Double(value) * cos(angle)
        }
        return 2 * (sine * sine + cosine * cosine).squareRoot() / Double(max(part.count, 1))
    }
}

struct MissingValue: Error {}

func require<T>(_ value: T?) throws -> T {
    guard let value else { throw MissingValue() }
    return value
}

/// A folder that is removed with the object.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "LibraryKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func callAsFunction(_ name: String) -> URL { url.appending(path: name) }

    /// Everything in the folder, hidden files included.
    var contents: [String] {
        get throws { try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)).sorted() }
    }
}
