import CoreMedia
import CoreVideo
import Foundation
import Synchronization

/// Makes up video, system audio and microphone sound, for tests and for a self-test without permissions.
///
/// Once per `Script.beatInterval` the picture flashes white and both audio tracks beep at the same moment, so that the
/// offset between picture and sound can be measured in the file. In between, a block moves over a gray picture and the
/// audio carries a quiet tone.
public final class SyntheticCaptureSource: CaptureSource {
    public enum Pace: Sendable {
        /// Samples arrive as time passes.
        case realTime
        /// Time stands still until `advance(by:)` is called.
        case manual
    }

    /// What happens when, in seconds since `start`.
    public struct Script: Sendable {
        /// Pixel size of the pretended screen; the preset scales it down.
        public var screenSize = CGSize(width: 1920, height: 1080)
        public var beatInterval = 1.0
        /// How long each flash and beep lasts.
        public var beatLength = 0.1
        /// How loud each beep is, in either track.
        public var beatAmplitude: Float = 0.5
        /// Times at which the screen does not change, so only idle frames are sent.
        public var stillScreen: [Range<Double>] = []
        /// Times at which the microphone delivers digital silence.
        public var silentMicrophone: [Range<Double>] = []
        /// The microphone stops delivering at this time, until `useDefaultMicrophone()` is called.
        public var microphoneLoss: Double?
        /// Whether the source reports the loss. Otherwise the sound just ends.
        public var reportsMicrophoneLoss = true
        /// Whether there is a default microphone to fall back to.
        public var hasDefaultMicrophone = true
        public var microphoneSampleRate = 48_000.0
        public var microphoneChannels = 1
        /// The capture ends with an error at this time.
        public var failure: Double?
        public init() {}
    }

    private struct Generator {
        var startTime = CMTime.zero
        var handler: (@Sendable (CaptureOutput) -> Void)?
        var frameRate = 30
        var size = CGSize.zero
        var hasMicrophone = false
        var hasSystemAudio = false
        var nextFrame = 0
        var nextMicrophoneSample = 0
        var nextSystemSample = 0
        var microphoneIsLost = false
        var hasReplacedMicrophone = false
        var pool: CVPixelBufferPool?
    }

    private let pace: Pace
    private let script: Script
    private let queue = DispatchQueue(label: "com.raykibul.chalkcast.synthetic", qos: .userInteractive)
    // Safe: both are used only on `queue`.
    private nonisolated(unsafe) var generator = Generator()
    private nonisolated(unsafe) var timer: (any DispatchSourceTimer)?
    private let manualTime = Mutex(CMTime(value: 1000, timescale: 1))
    private let visibleWindows = Mutex<[CGWindowID]>([])
    private let microphone = Mutex<String?>(nil)

    public init(pace: Pace = .realTime, script: Script = Script()) {
        self.pace = pace
        self.script = script
    }

    public var isRealTime: Bool { pace == .realTime }

    /// The list last passed to `start` or `updateVisibleWindows`.
    public var visibleWindowIDs: [CGWindowID] { visibleWindows.withLock { $0 } }

    /// What was last passed to `start` or `useMicrophone`.
    public var microphoneID: String? { microphone.withLock { $0 } }

    public func now() -> CMTime {
        isRealTime ? CMClockGetTime(CMClockGetHostTimeClock()) : manualTime.withLock { $0 }
    }

    public func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        let size = configuration.preset.videoSize(for: script.screenSize)
        visibleWindows.withLock { $0 = configuration.visibleWindowIDs }
        microphone.withLock { $0 = configuration.microphoneID }
        let start = now()
        queue.sync {
            generator = Generator(
                startTime: start,
                handler: handler,
                frameRate: configuration.preset.framesPerSecond,
                size: size,
                hasMicrophone: configuration.capturesMicrophone,
                hasSystemAudio: configuration.capturesSystemAudio
            )
            guard isRealTime else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(10))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                generate(until: now())
            }
            timer.resume()
            self.timer = timer
        }
        return size
    }

    public func stop() async {
        queue.sync {
            timer?.cancel()
            timer = nil
            generator.handler = nil
        }
    }

    public func useDefaultMicrophone() async throws {
        guard script.hasDefaultMicrophone else { throw RecordingError.noMicrophone }
        let now = now()
        queue.sync {
            let elapsed = (now - generator.startTime).seconds
            generator.nextMicrophoneSample = Int(elapsed * script.microphoneSampleRate)
            generator.microphoneIsLost = false
            generator.hasReplacedMicrophone = true
        }
    }

    public func useMicrophone(_ id: String?) async throws {
        try await useDefaultMicrophone()
        microphone.withLock { $0 = id }
    }

    /// Reports a place of the recorded window.
    public func moveWindow(to place: WindowPlace) { queue.sync { generator.handler?(.window(place)) } }

    /// Reports whether the picture can be turned to where the recorded window is.
    public func reportFollowingWindow(_ follows: Bool) { queue.sync { generator.handler?(.followsWindow(follows)) } }

    public func updateVisibleWindows(_ ids: [CGWindowID]) async throws { visibleWindows.withLock { $0 = ids } }

    // MARK: - Manual control

    /// Moves time on and delivers everything that happens meanwhile. Use steps of at most 0.25 s and let the session
    /// catch up in between, for example by reading its `statistics`.
    public func advance(by seconds: Double) {
        let time = manualTime.withLock { time in
            time = time + CMTime(seconds: seconds, preferredTimescale: 1_000_000)
            return time
        }
        queue.sync { generate(until: time) }
    }

    /// Moves time on without delivering anything.
    public func skip(by seconds: Double) {
        manualTime.withLock { $0 = $0 + CMTime(seconds: seconds, preferredTimescale: 1_000_000) }
    }

    /// Delivers one evenly gray frame with any timestamp.
    public func sendFrame(at time: CMTime, luma: UInt8, isComplete: Bool = true) {
        queue.sync { deliverFrame(at: time, luma: luma, block: nil, isComplete: isComplete) }
    }

    /// Delivers a microphone buffer with any timestamp, filled with a tone.
    public func sendMicrophone(at time: CMTime, duration: Double, amplitude: Float) {
        queue.sync {
            let rate = script.microphoneSampleRate
            let samples = (0..<Int(duration * rate)).map { amplitude * sin(Float(Double($0) * 2 * .pi * 1000 / rate)) }
            if let sample = Self.audio(samples, rate: rate, channels: script.microphoneChannels, at: time) {
                generator.handler?(.microphone(sample))
            }
        }
    }

    /// Ends the capture like an unplugged display does.
    public func fail(with error: RecordingError) {
        queue.sync {
            generator.handler?(.stopped(error))
            generator.handler = nil
        }
    }

    // MARK: - Generating

    private func generate(until time: CMTime) {
        let elapsed = (time - generator.startTime).seconds
        while generator.handler != nil {
            // Deliver in time order across the three kinds.
            let frameTime = Double(generator.nextFrame) / Double(generator.frameRate)
            let microphoneTime = Double(generator.nextMicrophoneSample + 1024) / script.microphoneSampleRate
            let systemTime = Double(generator.nextSystemSample + 960) / 48_000
            let hasMicrophone = generator.hasMicrophone && !generator.microphoneIsLost
            let next = min(
                frameTime,
                hasMicrophone ? microphoneTime : .infinity,
                generator.hasSystemAudio ? systemTime : .infinity
            )
            guard next <= elapsed else { return }
            if let failure = script.failure, next >= failure {
                generator.handler?(.stopped(.captureStopped("synthetic failure")))
                generator.handler = nil
            } else if next == frameTime {
                makeFrame(at: frameTime)
            } else if next == microphoneTime, hasMicrophone {
                makeMicrophone(endingAt: microphoneTime)
            } else {
                makeSystemAudio()
            }
        }
    }

    private func isBeat(_ time: Double) -> Bool {
        // Half a microsecond keeps rounding from moving a beat to the next frame.
        (time + 0.000_000_5).truncatingRemainder(dividingBy: script.beatInterval) < script.beatLength
    }

    private func sourceTime(_ index: Int, rate: Double) -> CMTime {
        generator.startTime + CMTime(seconds: Double(index) / rate, preferredTimescale: 1_000_000_000)
    }

    private func makeFrame(at time: Double) {
        let index = generator.nextFrame
        generator.nextFrame += 1
        let isStill = script.stillScreen.contains { $0.contains(time) }
        deliverFrame(
            at: sourceTime(index, rate: Double(generator.frameRate)),
            luma: isBeat(time) ? 235 : 60,
            block: index,
            isComplete: !isStill
        )
    }

    private func makeMicrophone(endingAt end: Double) {
        let first = generator.nextMicrophoneSample
        generator.nextMicrophoneSample += 1024
        if let loss = script.microphoneLoss, end >= loss, !generator.hasReplacedMicrophone {
            generator.microphoneIsLost = true
            if script.reportsMicrophoneLoss { generator.handler?(.microphoneLost) }
            return
        }
        let isSilent = script.silentMicrophone.contains { $0.contains(end) }
        let rate = script.microphoneSampleRate
        let samples = isSilent ? [Float](repeating: 0, count: 1024) : tone(from: first, count: 1024, rate: rate)
        let time = sourceTime(first, rate: rate)
        if let sample = Self.audio(samples, rate: rate, channels: script.microphoneChannels, at: time) {
            generator.handler?(.microphone(sample))
        }
    }

    private func makeSystemAudio() {
        let first = generator.nextSystemSample
        generator.nextSystemSample += 960
        let samples = tone(from: first, count: 960, rate: 48_000)
        if let sample = Self.audio(samples, rate: 48_000, channels: 2, at: sourceTime(first, rate: 48_000)) {
            generator.handler?(.systemAudio(sample))
        }
    }

    private func tone(from first: Int, count: Int, rate: Double) -> [Float] {
        (first..<first + count).map { index in
            let time = Double(index) / rate
            return isBeat(time)
                ? script.beatAmplitude * Float(sin(time * 2 * .pi * 1000)) : 0.01 * Float(sin(time * 2 * .pi * 220))
        }
    }

    private static func audio(_ samples: [Float], rate: Double, channels: Int, at time: CMTime) -> CapturedSample? {
        let interleaved = channels == 1 ? samples : samples.flatMap { Array(repeating: $0, count: channels) }
        let bytes = UInt32(channels * MemoryLayout<Float>.size)
        let stream = AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
            mBytesPerPacket: bytes,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytes,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        guard let format = try? CMAudioFormatDescription(audioStreamBasicDescription: stream) else { return nil }
        return CMSampleBuffer.pcm(interleaved, frames: samples.count, format: format, at: time).map(CapturedSample.init)
    }

    private func deliverFrame(at time: CMTime, luma: UInt8, block: Int?, isComplete: Bool) {
        guard let handler = generator.handler, let pixels = makePixels(luma: luma, block: block),
            let format = try? CMVideoFormatDescription(imageBuffer: pixels),
            let buffer = try? CMSampleBuffer(
                imageBuffer: pixels,
                formatDescription: format,
                sampleTiming: CMSampleTimingInfo(
                    duration: .invalid,
                    presentationTimeStamp: time,
                    decodeTimeStamp: .invalid
                )
            )
        else { return }
        handler(.video(CapturedSample(buffer), isComplete: isComplete))
    }

    private func makePixels(luma: UInt8, block: Int?) -> CVPixelBuffer? {
        if generator.pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelBufferWidthKey: Int(generator.size.width),
                kCVPixelBufferHeightKey: Int(generator.size.height),
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &generator.pool)
        }
        guard let pool = generator.pool else { return nil }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
        guard let pixels = created else { return nil }
        for (key, value) in [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] {
            CVBufferSetAttachment(pixels, key, value, .shouldPropagate)
        }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        for (plane, value) in [(0, luma), (1, 128)] {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, plane) else { return nil }
            let bytes = CVPixelBufferGetBytesPerRowOfPlane(pixels, plane)
            memset(base, Int32(value), bytes * CVPixelBufferGetHeightOfPlane(pixels, plane))
        }
        if let block, let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) {
            let side = min(CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels)) / 8
            let offset = block * 4 % max(1, CVPixelBufferGetWidth(pixels) - side)
            for row in 0..<side {
                memset(base + row * CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) + offset, 180, side)
            }
        }
        return pixels
    }
}
