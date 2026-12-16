import AVFoundation
import Synchronization

/// Reads a movie and writes it again, with a choice per media type between copying, converting and mixing.
///
/// `AVAssetExportSession` can do neither of the things needed here: keep the video as it is while mixing the audio, or
/// aim for a given size and bit rate.
enum Transcoder {
    enum Video: Sendable {
        case copy
        case encode(size: CGSize, bitRate: Int, codec: AVVideoCodecType)
    }

    enum Audio: Sendable {
        /// One stereo track with all source tracks summed.
        case mixed
        /// Each source track converted on its own.
        case separate
    }

    static func run(
        _ asset: AVURLAsset,
        range: CMTimeRange,
        video: Video,
        audio: Audio,
        to url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let writer = try AVAssetWriter(outputURL: url, fileType: AVFileType(forExtensionOf: url))
        writer.shouldOptimizeForNetworkUse = true

        var pumps = [try await videoPump(asset, video, end: range.end)]
        pumps += try await audioPumps(asset, audio)
        for pump in pumps {
            guard reader.canAdd(pump.output), writer.canAdd(pump.input) else { throw LibraryError.needsReencoding }
            reader.add(pump.output)
            writer.add(pump.input)
        }

        guard reader.startReading() else { throw reader.error ?? LibraryError.processingFailed }
        guard writer.startWriting() else { throw writer.error ?? LibraryError.processingFailed }
        writer.startSession(atSourceTime: range.start)

        do {
            let session = Session(reader: reader, writer: writer)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for pump in pumps {
                    group.addTask {
                        try await pump.run(session) { time in
                            guard pump.reportsProgress else { return }
                            progress(min(max((time - range.start).seconds / range.duration.seconds, 0), 1))
                        }
                    }
                }
                try await group.waitForAll()
            }
            writer.endSession(atSourceTime: range.end)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? LibraryError.processingFailed }
        } catch {
            // When one track fails, another may report being stopped first. The real reason is with the writer or reader.
            let reason = Task.isCancelled ? CancellationError() : writer.error ?? reader.error ?? error
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            throw reason
        }
    }

    // MARK: - Tracks

    private static func videoPump(_ asset: AVURLAsset, _ video: Video, end: CMTime) async throws -> Pump {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LibraryError.notAMovie }
        let (formats, transform) = try await track.load(.formatDescriptions, .preferredTransform)
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
        var holdsPicturesUntil: CMTime?
        switch video {
        case .copy:
            output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formats.first)
        case .encode(let size, let bitRate, let codec):
            holdsPicturesUntil = end
            output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                ]
            )
            input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: codec,
                    AVVideoWidthKey: Int(size.width),
                    AVVideoHeightKey: Int(size.height),
                    AVVideoScalingModeKey: AVVideoScalingModeResize,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: bitRate,
                        // Keeps seeking quick, and later trims close to where the user cuts.
                        AVVideoMaxKeyFrameIntervalDurationKey: 2,
                    ],
                ]
            )
        }
        output.alwaysCopiesSampleData = false
        input.transform = transform
        input.expectsMediaDataInRealTime = false
        return Pump(output: output, input: input, reportsProgress: true, holdsPicturesUntil: holdsPicturesUntil)
    }

    private static func audioPumps(_ asset: AVURLAsset, _ audio: Audio) async throws -> [Pump] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { return [] }
        switch audio {
        case .mixed:
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm(channels: 2))
            return [Pump(output: output, input: audioInput(channels: 2), reportsProgress: false)]
        case .separate:
            var pumps: [Pump] = []
            for track in tracks {
                let format = try await track.load(.formatDescriptions).first
                let channels = min(Int(format?.audioStreamBasicDescription?.mChannelsPerFrame ?? 2), 2)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm(channels: channels))
                pumps.append(Pump(output: output, input: audioInput(channels: channels), reportsProgress: false))
            }
            return pumps
        }
    }

    private static func pcm(channels: Int) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    private static func audioInput(channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 128_000 : 160_000,
            ]
        )
        input.expectsMediaDataInRealTime = false
        return input
    }

    // MARK: - Moving samples

    /// Safe to share: the pumps only read `status` and `error`, which AVFoundation allows from any thread, and the flag
    /// is guarded by its mutex.
    private final class Session: @unchecked Sendable {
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

    /// Moves the samples of one track. Safe to send: after setup, only the pump's own queue touches its output and
    /// input.
    private struct Pump: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let reportsProgress: Bool
        /// Set for decoded video, whose samples come without a duration. The encoder would then guess how long the last
        /// picture stays, and end the video early when that is a slide shown for a minute.
        var holdsPicturesUntil: CMTime?

        /// Runs on a queue of its own: reading a sample blocks until it is decoded, and a few exports blocking Swift's
        /// shared threads at once can starve AVFoundation of the threads it needs to decode.
        func run(_ session: Session, onSample: @escaping @Sendable (CMTime) -> Void) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue(label: "com.raykibul.chalkcast.transcoder", qos: .userInitiated).async {
                        let result = Result { try moveSamples(session, onSample: onSample) }
                        // One track failing must also end the others, which may be waiting for it.
                        if case .failure = result { session.stop() }
                        continuation.resume(with: result)
                    }
                }
            } onCancel: {
                session.stop()
            }
        }

        /// Waits by polling instead of `requestMediaDataWhenReady`, whose callback may never come again once the
        /// writer has failed, which would leave the export hanging.
        private func moveSamples(_ session: Session, onSample: (CMTime) -> Void) throws {
            defer { if session.writer.status == .writing { input.markAsFinished() } }
            var waiting = nextSample()
            while let sample = waiting {
                if session.isStopped { throw CancellationError() }
                guard session.writer.status == .writing else {
                    throw session.writer.error ?? LibraryError.processingFailed
                }
                guard input.isReadyForMoreMediaData else {
                    Thread.sleep(forTimeInterval: 0.003)
                    continue
                }
                waiting = nextSample()
                guard input.append(try lasting(sample, until: waiting)) else {
                    throw session.writer.error ?? LibraryError.processingFailed
                }
                onSample(sample.presentationTimeStamp)
            }
            if session.reader.status == .failed { throw session.reader.error ?? LibraryError.processingFailed }
        }

        private func nextSample() -> CMSampleBuffer? {
            while let sample = output.copyNextSampleBuffer() {
                // Readers also hand out empty buffers that only carry a marker.
                if CMSampleBufferGetNumSamples(sample) > 0 { return sample }
            }
            return nil
        }

        private func lasting(_ sample: CMSampleBuffer, until next: CMSampleBuffer?) throws -> CMSampleBuffer {
            guard let holdsPicturesUntil else { return sample }
            let start = sample.presentationTimeStamp
            let end = next?.presentationTimeStamp ?? holdsPicturesUntil
            guard end > start else { return sample }
            let timing = CMSampleTimingInfo(
                duration: end - start,
                presentationTimeStamp: start,
                decodeTimeStamp: .invalid
            )
            return try CMSampleBuffer(copying: sample, withNewTiming: [timing])
        }
    }
}
