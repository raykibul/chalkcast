import AVFoundation

/// The level of a microphone while nothing is recorded, for choosing one.
public enum MicrophoneLevels {
    /// Switches the microphone on, with the orange light in the menu bar, until the stream is dropped or its task is
    /// cancelled. Never asks for permission: without it, or without a microphone, the stream ends at once. nil is the
    /// system default.
    public static func live(of id: String?) -> AsyncStream<AudioLevel> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return continuation.finish() }
            let listener = MicrophoneListener {
                continuation.yield($0)
            } onFailure: {
                continuation.finish()
            }
            continuation.onTermination = { _ in listener.stop() }
            listener.start(id)
        }
    }

    /// Made-up levels that rise and fall like speech. Uses no device.
    public static func synthetic() -> AsyncStream<AudioLevel> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                var step = 0.0
                while !Task.isCancelled {
                    let rms = Float(0.02 + 0.1 * abs(sin(step) * sin(step * 0.37 + 1)))
                    continuation.yield(AudioLevel(rms: rms, peak: rms * 2.5))
                    step += 0.35
                    try? await Task.sleep(for: .milliseconds(67))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// @unchecked: everything that changes is used on `queue` only.
private final class MicrophoneListener: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.raykibul.chalkcast.microphone-level", qos: .userInitiated)
    private let onLevel: @Sendable (AudioLevel) -> Void
    private let onFailure: @Sendable () -> Void
    private let normalizer = AudioNormalizer(channels: 1)
    private var session: AVCaptureSession?
    private var isStopped = false
    private var peak: Float = 0
    private var lastReport = CMTime.negativeInfinity

    init(onLevel: @escaping @Sendable (AudioLevel) -> Void, onFailure: @escaping @Sendable () -> Void) {
        self.onLevel = onLevel
        self.onFailure = onFailure
    }

    func start(_ id: String?) {
        queue.async { [self] in
            guard !isStopped else { return }
            let session = AVCaptureSession()
            let output = AVCaptureAudioDataOutput()
            guard let found = MicrophoneDevices.current(id: id), let device = AVCaptureDevice(uniqueID: found.id),
                let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input),
                session.canAddOutput(output)
            else { return onFailure() }
            session.addInput(input)
            session.addOutput(output)
            output.setSampleBufferDelegate(self, queue: queue)
            self.session = session
            session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            session?.stopRunning()
            session = nil
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sample: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard !isStopped, let samples = normalizer.convert(sample) else { return }
        let level = AudioLevel(samples: samples)
        peak = max(peak, level.peak)
        let time = sample.presentationTimeStamp
        guard time - lastReport >= CMTime(value: 1, timescale: 15) else { return }
        lastReport = time
        onLevel(AudioLevel(rms: level.rms, peak: peak))
        peak = 0
    }
}
