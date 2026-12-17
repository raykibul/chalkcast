import AVFoundation

/// Only the microphone, for recordings whose picture does not come from ScreenCaptureKit. Delivers `.microphone` and
/// `.microphoneLost`, with times on the Mac's host clock, so that it fits pictures stamped with that clock.
///
/// `start` never causes a permission prompt: it throws `RecordingError.microphoneNotPermitted` instead.
// @unchecked: the variables are used only on `control`. Starting and stopping a capture session blocks, so it has a
// queue of its own.
public final class MicrophoneCaptureSource: NSObject, CaptureSource, @unchecked Sendable {
    private let control = DispatchQueue(label: "com.raykibul.chalkcast.capture.microphone.control", qos: .userInitiated)
    private let samples = DispatchQueue(label: "com.raykibul.chalkcast.capture.microphone", qos: .userInteractive)
    private var session: AVCaptureSession?
    private var receiver: Receiver?
    private var deviceID: String?
    private var handler: (@Sendable (CaptureOutput) -> Void)?
    private var isStopped = false
    private var watch: Task<Void, Never>?
    private var errorToken: (any NSObjectProtocol)?

    public override init() {}

    deinit {
        watch?.cancel()
        if let errorToken { NotificationCenter.default.removeObserver(errorToken) }
        session?.stopRunning()
    }

    public func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    /// There is no picture, so the size is zero.
    public func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        try await onControl {
            guard !self.isStopped else { throw RecordingError.cancelled }
            self.handler = handler
            try self.open(MicrophoneDevices.current(id: configuration.microphoneID)?.id)
            self.watchDevices()
        }
        return .zero
    }

    public func stop() async {
        try? await onControl {
            self.isStopped = true
            self.watch?.cancel()
            self.handler = nil
            self.close()
        }
    }

    public func useDefaultMicrophone() async throws {
        try await onControl {
            guard !self.isStopped, self.handler != nil else { throw RecordingError.invalidState }
            self.close()
            try self.open(MicrophoneDevices.current(id: nil)?.id)
        }
    }

    /// Goes on with the one in use if the other can't be opened.
    public func useMicrophone(_ id: String?) async throws {
        try await onControl {
            guard !self.isStopped, self.handler != nil else { throw RecordingError.invalidState }
            guard let new = MicrophoneDevices.current(id: id)?.id else { throw RecordingError.noMicrophone }
            let old = self.deviceID
            guard new != old else { return }
            self.close()
            do {
                try self.open(new)
            } catch {
                if let old {
                    do { try self.open(old) } catch { self.handler?(.microphoneLost) }
                }
                throw error
            }
        }
    }

    private func onControl(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            control.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    // MARK: - On the control queue

    private func open(_ id: String?) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw RecordingError.microphoneNotPermitted
        }
        guard let handler, let device = id.flatMap(AVCaptureDevice.init(uniqueID:)) else {
            throw RecordingError.noMicrophone
        }
        let session = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        let receiver = Receiver(session: session, handler: handler)
        output.setSampleBufferDelegate(receiver, queue: samples)
        session.beginConfiguration()
        guard let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input),
            session.canAddOutput(output)
        else {
            session.commitConfiguration()
            throw RecordingError.noMicrophone
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        errorToken = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { _ in handler(.microphoneLost) }
        session.startRunning()
        self.session = session
        self.receiver = receiver
        deviceID = id
        guard session.isRunning else {
            close()
            throw RecordingError.noMicrophone
        }
    }

    private func close() {
        if let errorToken { NotificationCenter.default.removeObserver(errorToken) }
        errorToken = nil
        session?.stopRunning()
        session = nil
        receiver = nil
        deviceID = nil
    }

    private func watchDevices() {
        watch = Task { [weak self] in
            for await devices in MicrophoneDevices.changes() {
                guard let self else { return }
                try? await self.onControl {
                    guard let id = self.deviceID, !devices.contains(where: { $0.id == id }) else { return }
                    self.handler?(.microphoneLost)
                }
            }
        }
    }

    // MARK: - Samples

    private final class Receiver: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
        // @unchecked: the session is only asked for its clock, which any thread may do. Weak, because it owns this object.
        private weak let session: AVCaptureSession?
        private let handler: @Sendable (CaptureOutput) -> Void

        init(session: AVCaptureSession, handler: @escaping @Sendable (CaptureOutput) -> Void) {
            self.session = session
            self.handler = handler
        }

        func captureOutput(
            _ output: AVCaptureOutput,
            didOutput sampleBuffer: CMSampleBuffer,
            from connection: AVCaptureConnection
        ) {
            guard let sample = onHostClock(sampleBuffer, from: session?.synchronizationClock) else { return }
            handler(.microphone(CapturedSample(sample)))
        }
    }
}

/// The same sound with its time on the Mac's host clock. A capture session with only a microphone runs on the clock of
/// that microphone, which may start anywhere and drifts.
func onHostClock(_ sample: CMSampleBuffer, from clock: (any CMSyncProtocol)?) -> CMSampleBuffer? {
    let host = CMClockGetHostTimeClock()
    guard let clock else { return sample }
    let time = clock.convertTime(sample.presentationTimeStamp, to: host)
    guard time.isNumeric, var timing = try? sample.sampleTimingInfos().first else { return nil }
    timing.presentationTimeStamp = time
    timing.decodeTimeStamp = .invalid
    return try? CMSampleBuffer(copying: sample, withNewTiming: [timing])
}
