@preconcurrency import AVFoundation
import Synchronization

enum CameraHardwareChange: Sendable, Equatable {
    case connected(String)
    case disconnected(String)
}

/// What an open camera reports, from any thread unless noted.
struct CameraHardwareHandlers: Sendable {
    /// Called on the queue given to `open`.
    let onFrame: @Sendable (CameraFrame) -> Void
    /// Called with the current state on every opening, and again on every change.
    let onPortrait: @Sendable (Bool) -> Void
    /// The camera stopped because of an error. Can come more than once.
    let onError: @Sendable () -> Void
}

/// The part of the camera that needs a permission and a device. Kept thin because tests cannot reach the real one.
/// `CaptureSessionFrameSource` makes all calls from its own serial queue.
protocol CameraHardware: AnyObject, Sendable {
    /// Must not cause a permission prompt.
    var isAuthorized: Bool { get }
    /// Starts the camera and returns its ID. Frames arrive on `queue`.
    func open(
        deviceID: String?,
        queue: DispatchQueue,
        handlers: CameraHardwareHandlers
    ) throws -> String
    func close()
    /// Reports changes of any camera until `unwatch`.
    func watch(_ onChange: @escaping @Sendable (CameraHardwareChange) -> Void)
    func unwatch()
}

/// Cameras stamp pictures with the clock of their capture session, which need not be the Mac's.
enum HostTime {
    static func convert(_ time: CMTime, from clock: (any CMSyncProtocol)?) -> CMTime {
        guard let clock else { return time }
        let converted = clock.convertTime(time, to: CMClockGetHostTimeClock())
        return converted.isNumeric ? converted : time
    }
}

/// `AVCaptureSession` at 720p or 1080p, 30 fps, BGRA.
// @unchecked: the variables are used exclusively on the queue of the owning CaptureSessionFrameSource.
final class CaptureSessionCamera: CameraHardware, @unchecked Sendable {
    private let resolution: CameraResolution
    private var session: AVCaptureSession?
    private var receiver: FrameReceiver?
    private var portraitObservation: NSKeyValueObservation?
    private var errorObserver: NotificationObserver?
    private var deviceObservers: [NotificationObserver] = []

    init(resolution: CameraResolution) { self.resolution = resolution }

    var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    func open(
        deviceID: String?,
        queue: DispatchQueue,
        handlers: CameraHardwareHandlers
    ) throws -> String {
        let device = deviceID.map { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
        guard let device else { throw CameraSourceError.cameraNotFound }
        guard let input = try? AVCaptureDeviceInput(device: device) else { throw CameraSourceError.cannotOpenCamera }

        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        let isPhone = CameraDevices.isPhone(device)
        let receiver = FrameReceiver(session: session, limitsRate: isPhone, onFrame: handlers.onFrame)
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(receiver, queue: queue)

        session.beginConfiguration()
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CameraSourceError.cannotOpenCamera
        }
        session.addInput(input)
        session.addOutput(output)
        // A phone sends its screen as it is; the pipeline cuts it to size.
        session.sessionPreset = !isPhone && session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        session.commitConfiguration()
        if !isPhone, resolution == .hd1080, session.canSetSessionPreset(.hd1920x1080) {
            let standard = session.sessionPreset
            session.sessionPreset = .hd1920x1080
            // Some webcams only manage a few pictures a second at this size. Smooth is worth more than sharp.
            let rates = device.activeFormat.videoSupportedFrameRateRanges.map(\.maxFrameRate)
            if (rates.max() ?? 0) < 29 { session.sessionPreset = standard }
        }
        Self.limitFrameRate(of: device)

        errorObserver = NotificationObserver(AVCaptureSession.runtimeErrorNotification, object: session) { _ in
            handlers.onError()
        }
        session.startRunning()
        self.session = session
        self.receiver = receiver
        guard session.isRunning else {
            close()
            throw CameraSourceError.cannotOpenCamera
        }
        portraitObservation = device.observe(\.isPortraitEffectActive, options: [.initial, .new]) { _, change in
            if let isActive = change.newValue { handlers.onPortrait(isActive) }
        }
        return device.uniqueID
    }

    func close() {
        errorObserver?.cancel()
        errorObserver = nil
        portraitObservation?.invalidate()
        portraitObservation = nil
        session?.stopRunning()
        session = nil
        receiver = nil
    }

    func watch(_ onChange: @escaping @Sendable (CameraHardwareChange) -> Void) {
        deviceObservers = [
            NotificationObserver(AVCaptureDevice.wasConnectedNotification) {
                if let device = $0.object as? AVCaptureDevice { onChange(.connected(device.uniqueID)) }
            },
            NotificationObserver(AVCaptureDevice.wasDisconnectedNotification) {
                if let device = $0.object as? AVCaptureDevice { onChange(.disconnected(device.uniqueID)) }
            },
        ]
    }

    func unwatch() {
        for observer in deviceObservers { observer.cancel() }
        deviceObservers = []
    }

    /// Cameras that can do 60 fps would otherwise double the work.
    private static func limitFrameRate(of device: AVCaptureDevice) {
        let thirty = CMTime(value: 1, timescale: 30)
        // A duration outside the supported ranges raises an exception, and some cameras only offer 30.00003 fps.
        let supportsThirty = device.activeFormat.videoSupportedFrameRateRanges.contains {
            $0.minFrameDuration <= thirty && $0.maxFrameDuration >= thirty
        }
        guard supportsThirty, (try? device.lockForConfiguration()) != nil else { return }
        device.activeVideoMinFrameDuration = thirty
        device.unlockForConfiguration()
    }
}

private final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // @unchecked: the session is only asked for its clock, which any thread may do. Weak, because it owns this object.
    // `limit` is used exclusively on the queue of the output.
    private weak let session: AVCaptureSession?
    private var limit: FrameRateLimit?
    private let onFrame: @Sendable (CameraFrame) -> Void

    init(session: AVCaptureSession, limitsRate: Bool, onFrame: @escaping @Sendable (CameraFrame) -> Void) {
        self.session = session
        limit = limitsRate ? FrameRateLimit() : nil
        self.onFrame = onFrame
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard limit?.accepts(time) ?? true else { return }
        onFrame(
            CameraFrame(pixelBuffer: pixelBuffer, time: HostTime.convert(time, from: session?.synchronizationClock))
        )
    }
}
