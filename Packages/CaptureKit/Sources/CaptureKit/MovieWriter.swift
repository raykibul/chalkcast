import AVFoundation

/// Writes the in-progress `.mov` in fragments. Times are file times starting at zero. Used only from the session's
/// actor.
final class MovieWriter {
    enum AppendResult { case written, encoderBusy, failed }

    struct AudioInput {
        let track: AudioTrack
        let input: AVAssetWriterInput
        /// Sound waits here while the encoder is busy; unlike a frame it is never dropped.
        var pending: [CMSampleBuffer] = []
    }

    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var videoFormat: CMVideoFormatDescription?
    private let waitsForEncoder: Bool
    private let acceptsVideo: @Sendable () -> Bool
    private(set) var microphone: AudioInput?
    private(set) var systemAudio: AudioInput?

    var failure: RecordingError? {
        guard writer.status == .failed else { return nil }
        return .writingFailed(writer.error?.localizedDescription ?? "unknown error")
    }

    /// `acceptsVideo` lets tests make the encoder look busy.
    init(
        url: URL,
        size: CGSize,
        configuration: RecordingConfiguration,
        waitsForEncoder: Bool,
        acceptsVideo: @escaping @Sendable () -> Bool = { true }
    ) throws {
        self.url = url
        self.acceptsVideo = acceptsVideo
        self.waitsForEncoder = waitsForEncoder
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(value: 2, timescale: 1)
        writer.movieTimeScale = 90_000

        let preset = configuration.preset
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: preset.bitrate(for: configuration.codec),
            AVVideoExpectedSourceFrameRateKey: preset.framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
            AVVideoAllowFrameReorderingKey: false,
        ]
        if configuration.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let settings: [String: Any] = [
            AVVideoCodecKey: configuration.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RecordingError.writingFailed("unsupported video settings")
        }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        video.mediaTimeScale = 90_000
        writer.add(video)

        // The microphone comes first: players that play only one audio track take the first.
        if configuration.capturesMicrophone { microphone = try addAudio(channels: 1, bitrate: 128_000) }
        if configuration.capturesSystemAudio { systemAudio = try addAudio(channels: 2, bitrate: 160_000) }

        guard writer.startWriting() else {
            throw RecordingError.writingFailed(writer.error?.localizedDescription ?? "unknown error")
        }
        writer.startSession(atSourceTime: .zero)
    }

    private func addAudio(channels: Int, bitrate: Int) throws -> AudioInput {
        let input = AVAssetWriterInput(
            mediaType: .audio,
            outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: AudioNormalizer.sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: bitrate,
            ]
        )
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        return AudioInput(track: try AudioTrack(channels: channels), input: input)
    }

    func appendVideo(_ pixels: CVPixelBuffer, at time: CMTime, duration: CMTime) -> AppendResult {
        if waitsForEncoder { waitUntilReady(video) }
        guard writer.status == .writing else { return .failed }
        guard video.isReadyForMoreMediaData, acceptsVideo() else { return .encoderBusy }
        if videoFormat.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: pixels) }) ?? true {
            videoFormat = try? CMVideoFormatDescription(imageBuffer: pixels)
        }
        guard let videoFormat,
            let sample = try? CMSampleBuffer(
                imageBuffer: pixels,
                formatDescription: videoFormat,
                sampleTiming: CMSampleTimingInfo(
                    duration: duration,
                    presentationTimeStamp: time,
                    decodeTimeStamp: .invalid
                )
            )
        else { return .encoderBusy }
        return video.append(sample) ? .written : .failed
    }

    func appendMicrophone(_ samples: [Float], at start: CMTime, on timeline: RecordingTimeline) {
        guard let buffers = microphone?.track.place(samples, at: start, on: timeline) else { return }
        microphone?.pending += buffers
        flushAudio()
    }

    func appendSystemAudio(_ sample: CMSampleBuffer, on timeline: RecordingTimeline) {
        guard let track = systemAudio?.track, let samples = track.normalize(sample) else { return }
        systemAudio?.pending += track.place(samples, at: sample.presentationTimeStamp, on: timeline)
        flushAudio()
    }

    /// Whether both audio tracks reach `time`.
    func hasAudio(upTo time: CMTime) -> Bool {
        [microphone, systemAudio].allSatisfy { $0.map { $0.track.end >= time } ?? true }
    }

    /// Writes silence into audio tracks that are more than `slack` behind `time`.
    func fillAudio(to time: CMTime, slack: CMTime = .zero) {
        if let track = microphone?.track, track.end + slack < time { microphone?.pending += track.fill(to: time) }
        if let track = systemAudio?.track, track.end + slack < time { systemAudio?.pending += track.fill(to: time) }
        flushAudio()
    }

    func flushAudio() {
        Self.flush(&microphone, writer, waits: waitsForEncoder)
        Self.flush(&systemAudio, writer, waits: waitsForEncoder)
    }

    private static func flush(_ audio: inout AudioInput?, _ writer: AVAssetWriter, waits: Bool) {
        guard let input = audio?.input, let pending = audio?.pending, !pending.isEmpty else { return }
        var written = 0
        while written < pending.count, writer.status == .writing {
            if waits { waitUntilReady(input, writer) }
            guard input.isReadyForMoreMediaData, input.append(pending[written]) else { break }
            written += 1
        }
        audio?.pending.removeFirst(written)
    }

    /// Ends the file at `end`, waiting until `deadline` for the encoder to take the remaining sound. On an error the
    /// fragments written so far stay on disk. The file may be moved on its volume meanwhile.
    func finish(
        at end: CMTime,
        by deadline: ContinuousClock.Instant,
        isolation: isolated (any Actor)? = #isolation
    ) async throws {
        flushAudio()
        while writer.status == .writing, ContinuousClock.now < deadline,
            !(microphone?.pending.isEmpty ?? true) || !(systemAudio?.pending.isEmpty ?? true)
        {
            try? await Task.sleep(for: .milliseconds(5))
            flushAudio()
        }
        guard writer.status == .writing else { throw failure ?? .writingFailed("unknown error") }
        writer.endSession(atSourceTime: end)
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }
        guard writer.status == .completed else { throw failure ?? .writingFailed("unknown error") }
    }

    func cancel() {
        guard writer.status == .writing else { return }
        writer.cancelWriting()
    }

    /// Waits until the encoder can take a frame.
    func waitForVideo(by deadline: ContinuousClock.Instant, isolation: isolated (any Actor)? = #isolation) async {
        while writer.status == .writing, !video.isReadyForMoreMediaData || !acceptsVideo(), .now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func waitUntilReady(_ input: AVAssetWriterInput) { Self.waitUntilReady(input, writer) }

    /// Only for sources that do not run in real time; blocks for at most two seconds.
    private static func waitUntilReady(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) {
        for _ in 0..<2000 where !input.isReadyForMoreMediaData && writer.status == .writing { usleep(1000) }
    }
}
