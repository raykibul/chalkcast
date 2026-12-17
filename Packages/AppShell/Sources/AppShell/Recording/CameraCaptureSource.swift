import CameraKit
import CaptureKit
import CoreMedia
import Synchronization
import VideoToolbox

/// The whole camera picture as the video of a recording, with the sound of a microphone.
///
/// Camera frames and the microphone's sound both carry times of the Mac's host clock, so they need no matching up here.
/// The picture is the one the bubble would show, with the background the teacher chose.
final class CameraCaptureSource: CaptureSource {
    private struct State {
        var handler: (@Sendable (CaptureOutput) -> Void)?
        /// Set once the size of the video is known. Frames before that are only measured.
        var converter: FrameConverter?
        var user: CameraCoordinator.FullFrameUser?
        var consumer: CameraPipeline.ConsumerID?
        var wakefulness: Wakefulness?
        var isStopped = false
        var hasFailed = false
    }

    /// How long a camera may take to show its first picture. An iPhone needs a few seconds.
    static let patience = Duration.seconds(10)

    private let camera: CameraCoordinator
    /// Only its sound is used.
    private let microphone: any CaptureSource
    private let patience: Duration
    private let state = Mutex(State())
    private let sizes: AsyncStream<CGSize>
    private let sizeSink: AsyncStream<CGSize>.Continuation

    init(camera: CameraCoordinator, microphone: any CaptureSource, patience: Duration = CameraCaptureSource.patience) {
        self.camera = camera
        self.microphone = microphone
        self.patience = patience
        (sizes, sizeSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(1))
    }

    func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        do {
            return try await run(configuration, handler: handler)
        } catch {
            await stop()
            throw error
        }
    }

    private func run(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        let user = await camera.beginFullFrame { [weak self] in self?.cameraFailed() }
        let consumer = camera.pipeline.addConsumer { [weak self] in self?.receive($0) }
        state.withLock {
            $0.user = user
            $0.consumer = consumer
            $0.handler = handler
        }
        try checkStopped()

        let size = configuration.preset.videoSize(for: try await firstSize())
        guard let converter = FrameConverter(size: size) else { throw RecordingError.cameraUnavailable }
        let wakefulness = Wakefulness()
        state.withLock {
            $0.converter = converter
            $0.wakefulness = wakefulness
        }
        if configuration.capturesMicrophone {
            _ = try await microphone.start(configuration) { output in
                switch output {
                case .microphone, .microphoneLost: handler(output)
                case .stopped: handler(.microphoneLost)
                case .video, .systemAudio, .window, .followsWindow: break
                }
            }
        }
        try checkStopped()
        return size
    }

    private func checkStopped() throws {
        let (isStopped, hasFailed) = state.withLock { ($0.isStopped, $0.hasFailed) }
        if hasFailed { throw RecordingError.cameraUnavailable }
        if isStopped { throw RecordingError.cancelled }
    }

    private func firstSize() async throws -> CGSize {
        let limit = Task { [sizeSink, patience] in
            try await Task.sleep(for: patience)
            sizeSink.finish()
        }
        defer { limit.cancel() }
        for await size in sizes { return size }
        try checkStopped()
        throw RecordingError.cameraUnavailable
    }

    func stop() async {
        let old = state.withLock { state in
            let old = (state.user, state.consumer, state.wakefulness)
            state.handler = nil
            (state.user, state.consumer, state.wakefulness) = (nil, nil, nil)
            state.isStopped = true
            return old
        }
        sizeSink.finish()
        if let consumer = old.1 { camera.pipeline.removeConsumer(consumer) }
        await microphone.stop()
        if let user = old.0 { await camera.endFullFrame(user) }
    }

    func useDefaultMicrophone() async throws { try await microphone.useDefaultMicrophone() }

    func useMicrophone(_ id: String?) async throws { try await microphone.useMicrophone(id) }

    /// On the pipeline's queue.
    private func receive(_ frame: CameraFrame) {
        let (handler, converter) = state.withLock { ($0.handler, $0.converter) }
        guard let handler, let converter else {
            let buffer = frame.pixelBuffer
            sizeSink.yield(CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
            return
        }
        guard let sample = converter.sample(from: frame) else { return }
        handler(.video(CapturedSample(sample), isComplete: true))
    }

    private func cameraFailed() {
        let handler = state.withLock {
            $0.hasFailed = true
            return $0.converter == nil ? nil : $0.handler
        }
        sizeSink.finish()
        handler?(.stopped(.cameraUnavailable))
    }
}

/// Keeps the Mac and its display awake while it exists. A teacher who only talks does not touch the Mac for a long time.
private final class Wakefulness: Sendable {
    // Safe: the token is only handed back.
    private nonisolated(unsafe) let token = ProcessInfo.processInfo.beginActivity(
        options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled],
        reason: "Recording a lesson"
    )

    deinit { ProcessInfo.processInfo.endActivity(token) }
}

/// Turns camera frames into video frames of one size. Another camera may take over in the middle of a recording; its
/// picture is fitted in, with black bars if it has another shape.
// @unchecked: used only on the queue of the camera pipeline after `init`.
private final class FrameConverter: @unchecked Sendable {
    private let session: VTPixelTransferSession
    private let pool: CVPixelBufferPool
    private var format: CMVideoFormatDescription?

    init?(size: CGSize) {
        var session: VTPixelTransferSession?
        VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &session)
        let attributes: [CFString: Any] = [
            kCVPixelBufferWidthKey: Int(size.width),
            kCVPixelBufferHeightKey: Int(size.height),
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        guard let session, let pool else { return nil }
        let properties: [CFString: Any] = [
            kVTPixelTransferPropertyKey_ScalingMode: kVTScalingMode_Letterbox,
            // The colors of a screen recording.
            kVTPixelTransferPropertyKey_DestinationColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kVTPixelTransferPropertyKey_DestinationTransferFunction: kCVImageBufferTransferFunction_sRGB,
            kVTPixelTransferPropertyKey_DestinationYCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)
        self.session = session
        self.pool = pool
    }

    deinit { VTPixelTransferSessionInvalidate(session) }

    func sample(from frame: CameraFrame) -> CMSampleBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer, VTPixelTransferSessionTransferImage(session, from: frame.pixelBuffer, to: buffer) == noErr
        else { return nil }
        if format.map({ !CMVideoFormatDescriptionMatchesImageBuffer($0, imageBuffer: buffer) }) ?? true {
            format = try? CMVideoFormatDescription(imageBuffer: buffer)
        }
        guard let format else { return nil }
        let timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: frame.time,
            decodeTimeStamp: .invalid
        )
        return try? CMSampleBuffer(imageBuffer: buffer, formatDescription: format, sampleTiming: timing)
    }
}
