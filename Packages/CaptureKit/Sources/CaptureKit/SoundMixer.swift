import AVFoundation
import Accelerate
import Synchronization

/// Saves a movie with microphone and system sound as one with a single audio track, because YouTube, browsers and
/// messaging apps only play the first. The picture is copied as it is.
enum SoundMixer {
    /// Stops early when the task is cancelled. On an error an unfinished file may be left at `output`.
    static func mix(_ movie: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (duration, tracks) = try await asset.load(.duration, .tracks)
        guard let picture = tracks.first(where: { $0.mediaType == .video }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let formats = try await picture.load(.formatDescriptions)

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.movieTimeScale = 90_000

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats.first)
        video.mediaTimeScale = 90_000
        let videoOutput = AVAssetReaderTrackOutput(track: picture, outputSettings: nil)
        videoOutput.alwaysCopiesSampleData = false

        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: encoding)
        let audioOutput = AVAssetReaderAudioMixOutput(
            audioTracks: tracks.filter { $0.mediaType == .audio },
            audioSettings: samples
        )
        // The limiter changes the samples in place.
        audioOutput.alwaysCopiesSampleData = true

        guard reader.canAdd(videoOutput), reader.canAdd(audioOutput), writer.canAdd(video), writer.canAdd(audio) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        for output in [videoOutput, audioOutput] { reader.add(output) }
        for input in [video, audio] {
            input.expectsMediaDataInRealTime = false
            writer.add(input)
        }
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let work = Work(reader: reader, writer: writer)
        let videoPump = Pump(output: videoOutput, input: video, limiter: nil)
        let audioPump = Pump(output: audioOutput, input: audio, limiter: Limiter())
        do {
            async let pictures: Void = videoPump.run(work)
            async let sound: Void = audioPump.run(work)
            _ = try await (pictures, sound)
            writer.endSession(atSourceTime: duration)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        } catch {
            // When one track fails, the other may report being stopped first.
            let reason = Task.isCancelled ? CancellationError() : writer.error ?? reader.error ?? error
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw reason
        }
    }

    private static var samples: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: AudioNormalizer.sampleRate,
            AVNumberOfChannelsKey: Limiter.channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    private static var encoding: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: AudioNormalizer.sampleRate,
            AVNumberOfChannelsKey: Limiter.channels,
            AVEncoderBitRateKey: 160_000,
        ]
    }

    /// Shared by both pumps.
    // @unchecked: the pumps only read `status` and `error`, which any thread may do; the flag has its own lock.
    private final class Work: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
        private let stopped = Mutex(false)

        init(reader: AVAssetReader, writer: AVAssetWriter) {
            self.reader = reader
            self.writer = writer
        }

        var isStopped: Bool { stopped.withLock { $0 } }
        func stop() { stopped.withLock { $0 = true } }
    }

    /// Moves the samples of one track.
    // @unchecked: after setup only the pump's own queue touches its output, input and limiter.
    private struct Pump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let limiter: Limiter?

        /// On a queue of its own, because reading a sample blocks until it is there.
        func run(_ work: Work) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    DispatchQueue(label: "com.raykibul.chalkcast.mixing", qos: .userInitiated).async {
                        let result = Result { try move(work) }
                        // The other track may be waiting for this one.
                        if case .failure = result { work.stop() }
                        continuation.resume(with: result)
                    }
                }
            } onCancel: {
                work.stop()
            }
        }

        private func move(_ work: Work) throws {
            defer { if work.writer.status == .writing { input.markAsFinished() } }
            var waiting = next()
            while let sample = waiting {
                try autoreleasepool {
                    // `requestMediaDataWhenReady` may never call again once the writer has failed.
                    while !input.isReadyForMoreMediaData {
                        try check(work)
                        usleep(1000)
                    }
                    try check(work)
                    waiting = next()
                    try limiter?.limit(sample, before: waiting)
                    guard input.append(sample) else { throw work.writer.error ?? CocoaError(.fileWriteUnknown) }
                }
            }
            if work.reader.status == .failed { throw work.reader.error ?? CocoaError(.fileReadUnknown) }
        }

        private func check(_ work: Work) throws {
            if work.isStopped { throw CancellationError() }
            guard work.writer.status == .writing else { throw work.writer.error ?? CocoaError(.fileWriteUnknown) }
        }

        private func next() -> CMSampleBuffer? {
            while let sample = output.copyNextSampleBuffer() {
                // Readers also hand out empty buffers that only carry a marker.
                if sample.numSamples > 0 { return sample }
            }
            return nil
        }
    }
}

/// Turns sound down where two loud tracks together are louder than a file can hold, and slowly up again. Everything
/// below that stays as it is. Cutting the peaks off instead would be heard as crackling.
///
/// Interleaved stereo in blocks of a few milliseconds. The gain moves in a straight line across each block and is low
/// enough at both ends, so it is already down when a peak arrives.
final class Limiter {
    static let channels = 2
    /// -1 dBFS, since encoding can push peaks up a little.
    static let ceiling: Float = 0.89
    /// 5 ms at 48 kHz.
    private static let blockFrames = 240
    /// Per block: from silent to full in half a second.
    private static let release: Float = 0.01

    /// At the start of the next block.
    private var gain: Float = 1

    /// `next` is what follows, as the gain must be low enough before a peak at its beginning.
    func limit(_ sample: CMSampleBuffer, before next: CMSampleBuffer?) throws {
        let following = try next.map { try $0.withFloats { $0.first.map(Self.neededGain) ?? 1 } } ?? 1
        try sample.withFloats { blocks in
            for (index, block) in blocks.enumerated() {
                apply(to: block, next: index + 1 < blocks.count ? Self.neededGain(blocks[index + 1]) : following)
            }
        }
    }

    func apply(to block: UnsafeMutableBufferPointer<Float>, next: Float) {
        let needed = Self.neededGain(block)
        let end = min(needed, next, gain + Self.release, 1)
        // Only the very first block can start too high.
        var start = min(gain, needed)
        gain = end
        guard start < 1 || end < 1, let samples = block.baseAddress else { return }
        let frames = block.count / Self.channels
        var step = (end - start) / Float(frames)
        vDSP_vrampmul2(
            samples,
            samples + 1,
            Self.channels,
            &start,
            &step,
            samples,
            samples + 1,
            Self.channels,
            vDSP_Length(frames)
        )
    }

    static func neededGain(_ block: UnsafeMutableBufferPointer<Float>) -> Float {
        guard let samples = block.baseAddress else { return 1 }
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(block.count))
        return peak > ceiling ? ceiling / peak : 1
    }

    static func blocks(of samples: UnsafeMutableBufferPointer<Float>) -> [UnsafeMutableBufferPointer<Float>] {
        stride(from: 0, to: samples.count, by: blockFrames * channels).map {
            UnsafeMutableBufferPointer(rebasing: samples[$0..<min($0 + blockFrames * channels, samples.count)])
        }
    }
}

extension CMSampleBuffer {
    /// The samples in blocks for the limiter, which may change them.
    fileprivate func withFloats<Result>(
        _ body: ([UnsafeMutableBufferPointer<Float>]) throws -> Result
    ) throws -> Result {
        guard let data = dataBuffer else { throw CocoaError(.fileReadCorruptFile) }
        var length = 0
        var total = 0
        var bytes: UnsafeMutablePointer<CChar>?
        let status = CMBlockBufferGetDataPointer(
            data,
            atOffset: 0,
            lengthAtOffsetOut: &length,
            totalLengthOut: &total,
            dataPointerOut: &bytes
        )
        // In one piece, as the reader always delivers it.
        guard status == noErr, length == total, let bytes else { throw CocoaError(.fileReadCorruptFile) }
        let count = total / MemoryLayout<Float>.size
        return try bytes.withMemoryRebound(to: Float.self, capacity: count) {
            try body(Limiter.blocks(of: UnsafeMutableBufferPointer(start: $0, count: count)))
        }
    }
}
