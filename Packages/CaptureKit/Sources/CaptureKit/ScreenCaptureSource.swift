import AVFoundation
@preconcurrency import ScreenCaptureKit

/// Records the screen, system audio and microphone with ScreenCaptureKit. Never asks for permission: `start` throws
/// when screen recording or microphone access is missing.
public actor ScreenCaptureSource: CaptureSource {
    private var stream: SCStream?
    private var streamConfiguration: SCStreamConfiguration?
    private var configuration: RecordingConfiguration?
    private var receiver: StreamReceiver?
    private var activity: (any NSObjectProtocol)?
    private var isStopped = false
    private var microphoneWatch: Task<Void, Never>?
    private let visibleWindows = LatestSetting<[CGWindowID]>()

    public init() {}

    public nonisolated func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    public func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        guard stream == nil else { throw RecordingError.invalidState }
        guard CGPreflightScreenCaptureAccess() else { throw RecordingError.screenRecordingNotPermitted }
        if configuration.capturesMicrophone {
            guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
                throw RecordingError.microphoneNotPermitted
            }
            guard MicrophoneDevices.current(id: configuration.microphoneID) != nil else {
                throw RecordingError.noMicrophone
            }
        }

        let picture = try await CapturePicture(
            target: configuration.target,
            visibleWindowIDs: configuration.visibleWindowIDs
        )
        // ScreenCaptureKit can take long to answer. Whoever gave up meanwhile must not get a stream.
        guard !isStopped else { throw RecordingError.cancelled }
        let size = configuration.preset.videoSize(for: picture.pixelSize)
        let settings = Self.settings(for: configuration, picture: picture, size: size)
        let receiver = StreamReceiver(handler: handler)
        let stream = SCStream(filter: picture.filter, configuration: settings, delegate: receiver)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: receiver.videoQueue)
        if configuration.capturesSystemAudio {
            try stream.addStreamOutput(receiver, type: .audio, sampleHandlerQueue: receiver.audioQueue)
        }
        if configuration.capturesMicrophone {
            try stream.addStreamOutput(receiver, type: .microphone, sampleHandlerQueue: receiver.microphoneQueue)
        }
        self.stream = stream
        self.receiver = receiver
        self.configuration = configuration
        streamConfiguration = settings
        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            throw Self.recordingError(error)
        }
        guard self.stream === stream else {
            // `stop` was called while the stream was starting and could not stop it yet.
            try? await stream.stopCapture()
            throw RecordingError.cancelled
        }
        do {
            // Also applies what was asked for while the stream was starting.
            try await visibleWindows.start { [weak self] ids in try await self?.showWindows(ids) }
        } catch {
            await stop()
            throw Self.recordingError(error)
        }
        guard self.stream === stream else { throw RecordingError.cancelled }
        // A lesson on a still slide must not put the Mac to sleep.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleDisplaySleepDisabled, .idleSystemSleepDisabled],
            reason: "Recording a lesson"
        )
        watchMicrophone(handler: handler)
        return size
    }

    public func stop() async {
        isStopped = true
        microphoneWatch?.cancel()
        microphoneWatch = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        await visibleWindows.stop()
        guard let stream else { return }
        self.stream = nil
        // Fails when the stream has ended already, which is what we want.
        try? await stream.stopCapture()
        receiver = nil
    }

    public func useDefaultMicrophone() async throws {
        guard let stream, let streamConfiguration, let device = MicrophoneDevices.current(id: nil) else {
            throw RecordingError.noMicrophone
        }
        streamConfiguration.microphoneCaptureDeviceID = device.id
        try await stream.updateConfiguration(streamConfiguration)
        configuration?.microphoneID = device.id
    }

    /// Calls made before or during `start` take effect when it is done. Of overlapping calls the latest wins.
    public func updateVisibleWindows(_ ids: [CGWindowID]) async throws {
        do { try await visibleWindows.set(ids) } catch { throw Self.recordingError(error) }
    }

    private func showWindows(_ ids: [CGWindowID]) async throws {
        guard let stream, let configuration else { return }
        if case .window = configuration.target { return }
        let picture = try await CapturePicture(target: configuration.target, visibleWindowIDs: ids)
        try await stream.updateContentFilter(picture.filter)
        self.configuration?.visibleWindowIDs = ids
    }

    private static func settings(
        for configuration: RecordingConfiguration,
        picture: CapturePicture,
        size: CGSize
    ) -> SCStreamConfiguration {
        let settings = SCStreamConfiguration()
        settings.width = Int(size.width)
        settings.height = Int(size.height)
        if let sourceRect = picture.sourceRect { settings.sourceRect = sourceRect }
        settings.scalesToFit = true
        settings.preservesAspectRatio = true
        settings.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(configuration.preset.framesPerSecond)
        )
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.showsCursor = configuration.showsCursor
        settings.queueDepth = 6
        settings.capturesAudio = configuration.capturesSystemAudio
        settings.excludesCurrentProcessAudio = true
        settings.sampleRate = 48_000
        settings.channelCount = 2
        settings.captureMicrophone = configuration.capturesMicrophone
        settings.microphoneCaptureDeviceID =
            configuration.capturesMicrophone ? MicrophoneDevices.current(id: configuration.microphoneID)?.id : nil
        return settings
    }

    private func watchMicrophone(handler: @escaping @Sendable (CaptureOutput) -> Void) {
        guard configuration?.capturesMicrophone == true else { return }
        microphoneWatch = Task { [weak self] in
            for await devices in MicrophoneDevices.changes() {
                guard let self, let id = await self.streamConfiguration?.microphoneCaptureDeviceID else { return }
                if !devices.contains(where: { $0.id == id }) { handler(.microphoneLost) }
            }
        }
    }

    fileprivate static func recordingError(_ error: any Error) -> RecordingError {
        if let error = error as? RecordingError { return error }
        return switch (error as? SCStreamError)?.code {
        case .userStopped: .captureStoppedByUser
        case .userDeclined: .screenRecordingNotPermitted
        case .noDisplayList, .noWindowList, .noCaptureSource: .targetUnavailable
        default: .captureStopped(error.localizedDescription)
        }
    }
}

/// Receives the stream's callbacks on one queue per output and passes them on.
private final class StreamReceiver: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let videoQueue = DispatchQueue(label: "com.raykibul.chalkcast.capture.video", qos: .userInteractive)
    let audioQueue = DispatchQueue(label: "com.raykibul.chalkcast.capture.audio", qos: .userInteractive)
    let microphoneQueue = DispatchQueue(label: "com.raykibul.chalkcast.capture.microphone", qos: .userInteractive)
    private let handler: @Sendable (CaptureOutput) -> Void

    init(handler: @escaping @Sendable (CaptureOutput) -> Void) { self.handler = handler }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard buffer.isValid else { return }
        let sample = CapturedSample(buffer)
        switch type {
        case .screen: handler(.video(sample, isComplete: Self.isComplete(buffer)))
        case .audio: handler(.systemAudio(sample))
        case .microphone: handler(.microphone(sample))
        @unknown default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        handler(.stopped(ScreenCaptureSource.recordingError(error)))
    }

    private static func isComplete(_ buffer: CMSampleBuffer) -> Bool {
        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]]
        let status = (attachments?.first?[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:))
        return status == .complete
    }
}

/// The content filter for a target, with the area and pixel size that go with it.
struct CapturePicture {
    let filter: SCContentFilter
    /// Set for regions only, in points relative to the display.
    let sourceRect: CGRect?
    let pixelSize: CGSize

    init(target: CaptureTarget, visibleWindowIDs: [CGWindowID]) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw RecordingError.screenRecordingNotPermitted }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw ScreenCaptureSource.recordingError(error)
        }

        func displayFilter(_ id: CGDirectDisplayID) throws -> SCContentFilter {
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw RecordingError.targetUnavailable
            }
            // Leaving out the whole app also covers what opens later, such as menus and tooltips.
            let app = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            if app.isEmpty { log.error("The system does not list this app, so its windows are in the video") }
            let visible = content.windows.filter { visibleWindowIDs.contains($0.windowID) }
            return SCContentFilter(display: display, excludingApplications: app, exceptingWindows: visible)
        }

        var area: CGRect?
        switch target {
        case .display(let id):
            filter = try displayFilter(id)
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else {
                throw RecordingError.targetUnavailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
        case .region(let id, let rect):
            filter = try displayFilter(id)
            area = try Self.clampedRegion(rect, displaySize: filter.contentRect.size)
        case .camera:
            throw RecordingError.targetUnavailable
        }
        sourceRect = area
        let scale = CGFloat(filter.pointPixelScale)
        let points = area?.size ?? filter.contentRect.size
        pixelSize = CGSize(width: points.width * scale, height: points.height * scale)
        guard pixelSize.width >= 2, pixelSize.height >= 2 else { throw RecordingError.targetUnavailable }
    }

    /// The part of `rect` on the display, on whole points.
    static func clampedRegion(_ rect: CGRect, displaySize: CGSize) throws -> CGRect {
        let area = rect.standardized.integral.intersection(CGRect(origin: .zero, size: displaySize))
        guard !area.isNull, area.width >= 2, area.height >= 2 else { throw RecordingError.targetUnavailable }
        return area
    }
}
