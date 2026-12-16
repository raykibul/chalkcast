@preconcurrency import AVFoundation
import Synchronization

enum CameraHardwareChange: Sendable, Equatable {
    case connected(String)
    case disconnected(String)
    case stoppedWithError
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
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onPortrait: @escaping @Sendable (Bool) -> Void
    ) throws -> String
    func close()
    /// Reports changes of any camera until `unwatch`.
    func watch(_ onChange: @escaping @Sendable (CameraHardwareChange) -> Void)
    func unwatch()
}

/// `AVCaptureSession` at 720p, 30 fps, BGRA.
// @unchecked: the variables are used exclusively on the queue of the owning CaptureSessionFrameSource.
final class CaptureSessionCamera: CameraHardware, @unchecked Sendable {
    private var session: AVCaptureSession?
    private var receiver: FrameReceiver?
    private var portraitObservation: NSKeyValueObservation?
    private var errorObserver: NotificationObserver?
    private var deviceObservers: [NotificationObserver] = []
    private var onChange: (@Sendable (CameraHardwareChange) -> Void)?

    var isAuthorized: Bool { AVCaptureDevice.authorizationStatus(for: .video) == .authorized }

    func open(
        deviceID: String?,
        queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onPortrait: @escaping @Sendable (Bool) -> Void
    ) throws -> String {
        let device = deviceID.map { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
        guard let device else { throw CameraSourceError.cameraNotFound }
        guard let input = try? AVCaptureDeviceInput(device: device) else { throw CameraSourceError.cannotOpenCamera }

        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        let receiver = FrameReceiver(onFrame: onFrame)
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
        session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
        session.commitConfiguration()
        Self.limitFrameRate(of: device)

        if let onChange {
            errorObserver = NotificationObserver(AVCaptureSession.runtimeErrorNotification, object: session) { _ in
                onChange(.stoppedWithError)
            }
        }
        session.startRunning()
        self.session = session
        self.receiver = receiver
        guard session.isRunning else {
            close()
            throw CameraSourceError.cannotOpenCamera
        }
        if device.isPortraitEffectActive { onPortrait(true) }
        portraitObservation = device.observe(\.isPortraitEffectActive, options: [.new]) { _, change in
            if let isActive = change.newValue { onPortrait(isActive) }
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
        self.onChange = onChange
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
        onChange = nil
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

private final class FrameReceiver: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, Sendable {
    private let onFrame: @Sendable (CameraFrame) -> Void

    init(onFrame: @escaping @Sendable (CameraFrame) -> Void) { self.onFrame = onFrame }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        onFrame(CameraFrame(pixelBuffer: pixelBuffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
}
