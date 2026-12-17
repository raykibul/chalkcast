import AVFoundation
@preconcurrency import ScreenCaptureKit
import Synchronization

/// Records the screen, system audio and microphone with ScreenCaptureKit. Never asks for permission: `start` throws
/// when screen recording or microphone access is missing.
public actor ScreenCaptureSource: CaptureSource {
    private var stream: SCStream?
    private var streamConfiguration: SCStreamConfiguration?
    /// What of the configuration changes while recording.
    private struct Settings: Sendable, Equatable {
        var sourceRect: CGRect
        var destinationRect: CGRect
        var microphoneID: String?
    }
    private var settings: SharedSettings<Settings>?
    private var configuration: RecordingConfiguration?
    private var receiver: StreamReceiver?
    private var activity: (any NSObjectProtocol)?
    private var isStopped = false
    private var microphoneWatch: Task<Void, Never>?
    /// What the stream shows: of this app, and for a window target, where that window is.
    private struct Scene: Sendable {
        var visibleWindowIDs: [CGWindowID]
        var layout: WindowLayout?
        /// What the layout was made for.
        var windowFrame = CGRect.zero
    }
    private let scene = LatestSetting<Scene>()
    private var wantedScene = Scene(visibleWindowIDs: [])
    private var shownScene = Scene(visibleWindowIDs: [])
    private var windowWatch: WindowWatch?
    private var windowTimer: Task<Void, Never>?
    private var windowRetries: Task<Void, Never>?
    private var videoSize = CGSize.zero
    /// Whether `updateVisibleWindows` was called, whose list then counts instead of the one in the configuration.
    private var hasNewWindowList = false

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

        if !hasNewWindowList { wantedScene.visibleWindowIDs = configuration.visibleWindowIDs }
        let shown = wantedScene.visibleWindowIDs
        let picture = try await CapturePicture(target: configuration.target, visibleWindowIDs: shown)
        // ScreenCaptureKit can take long to answer. Whoever gave up meanwhile must not get a stream.
        guard !isStopped else { throw RecordingError.cancelled }
        let size = configuration.preset.videoSize(for: picture.pixelSize)
        videoSize = size
        let settings = Self.settings(for: configuration, picture: picture, size: size)
        var watch: WindowWatch?
        if case .window(let id) = configuration.target, let place = picture.windowPlace {
            wantedScene.layout = picture.windowLayout(in: size)
            wantedScene.windowFrame = place.frame
            if let layout = wantedScene.layout { settings.destinationRect = layout.destinationRect }
            watch = WindowWatch(id: id, place: place) { [weak self] change in
                switch change {
                case .closed: handler(.stopped(.targetUnavailable))
                case .moved(let place):
                    handler(.window(place))
                    Task { await self?.windowMoved() }
                }
            }
            handler(.window(place))
        }
        shownScene = Scene(visibleWindowIDs: shown, layout: wantedScene.layout)
        windowWatch = watch
        let receiver = StreamReceiver(watch: watch, handler: handler)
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
        self.settings = SharedSettings(
            Settings(
                sourceRect: settings.sourceRect,
                destinationRect: settings.destinationRect,
                microphoneID: settings.microphoneCaptureDeviceID
            )
        ) { [weak self] in try await self?.apply($0) }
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
            try await scene.start { [weak self] in try await self?.show($0) }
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
        if let watch {
            windowTimer = Task {
                while !Task.isCancelled {
                    watch.look()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            // Not in the timer: a stream that takes long to answer must not keep it from looking.
            windowRetries = Task { [scene] in
                await scene.keepTrying(every: .milliseconds(250), patience: .seconds(1)) {
                    handler(.followsWindow($0))
                }
            }
        }
        return size
    }

    public func stop() async {
        isStopped = true
        microphoneWatch?.cancel()
        microphoneWatch = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        windowTimer?.cancel()
        windowTimer = nil
        windowRetries?.cancel()
        windowRetries = nil
        await scene.stop()
        guard let stream else { return }
        self.stream = nil
        // Fails when the stream has ended already, which is what we want.
        try? await stream.stopCapture()
        receiver = nil
    }

    public func useDefaultMicrophone() async throws { try await useMicrophone(nil) }

    public func useMicrophone(_ id: String?) async throws {
        guard let settings, configuration?.capturesMicrophone == true,
            let device = MicrophoneDevices.current(id: id)
        else { throw RecordingError.noMicrophone }
        try await settings.change { $0.microphoneID = device.id }
    }

    private func apply(_ settings: Settings) async throws {
        guard let stream, let streamConfiguration else { throw RecordingError.invalidState }
        streamConfiguration.sourceRect = settings.sourceRect
        streamConfiguration.destinationRect = settings.destinationRect
        streamConfiguration.microphoneCaptureDeviceID = settings.microphoneID
        try await stream.updateConfiguration(streamConfiguration)
    }

    /// Calls made before or during `start` take effect when it is done. Of overlapping calls the latest wins.
    public func updateVisibleWindows(_ ids: [CGWindowID]) async throws {
        hasNewWindowList = true
        wantedScene.visibleWindowIDs = ids
        do { try await scene.set(wantedScene) } catch { throw Self.recordingError(error) }
    }

    /// Follows the window to its latest place.
    private func windowMoved() async {
        guard let place = windowWatch?.place, place.isVisible,
            let layout = WindowLayout(
                window: place.frame,
                displays: WindowLayout.Display.connected(),
                videoSize: videoSize
            ),
            layout != wantedScene.layout || place.frame != wantedScene.windowFrame
        else { return }
        wantedScene.layout = layout
        wantedScene.windowFrame = place.frame
        // Tried again by `windowRetries`.
        do { try await scene.set(wantedScene) } catch { log.error("Could not follow the window") }
    }

    private func show(_ wanted: Scene) async throws {
        guard let stream, let settings, let configuration else { return }
        let changesDisplay = wanted.layout?.displayID != shownScene.layout?.displayID
        // Until this has worked: after a failure the stream may show any part of either display.
        if changesDisplay { windowWatch?.setTurning(true) }
        if changesDisplay || Set(wanted.visibleWindowIDs) != Set(shownScene.visibleWindowIDs) {
            let picture = try await CapturePicture(
                target: configuration.target,
                visibleWindowIDs: wanted.visibleWindowIDs,
                displayID: wanted.layout?.displayID
            )
            try await stream.updateContentFilter(picture.filter)
            shownScene.visibleWindowIDs = wanted.visibleWindowIDs
            if changesDisplay { shownScene.layout = nil }
        }
        if let layout = wanted.layout, layout != shownScene.layout {
            try await settings.change {
                $0.sourceRect = layout.sourceRect
                $0.destinationRect = layout.destinationRect
            }
            shownScene.layout = layout
        }
        if wanted.layout != nil { windowWatch?.setShownFrame(wanted.windowFrame) }
        windowWatch?.setTurning(false)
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
                guard let self, let id = await self.settings?.current.microphoneID else { return }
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
    private let watch: WindowWatch?
    private let handler: @Sendable (CaptureOutput) -> Void
    /// The latest picture that may not show the window yet.
    private let doubtful = Mutex<CapturedSample?>(nil)

    init(watch: WindowWatch?, handler: @escaping @Sendable (CaptureOutput) -> Void) {
        self.watch = watch
        self.handler = handler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard buffer.isValid else { return }
        let sample = CapturedSample(buffer)
        switch type {
        case .screen:
            let isComplete = Self.isComplete(buffer)
            guard isComplete, let watch else { return handler(.video(sample, isComplete: isComplete)) }
            switch watch.look(atPictureFrom: buffer.presentationTimeStamp.seconds) {
            case .shows:
                doubtful.withLock { $0 = nil }
                handler(.video(sample, isComplete: true))
            case .doesNotShow:
                doubtful.withLock { $0 = nil }
                handler(.video(sample, isComplete: false))
            case .mayShow:
                handler(.video(sample, isComplete: false))
                doubtful.withLock { $0 = sample }
                videoQueue.asyncAfter(deadline: .now() + 1.5 * WindowWatch.settlingTime) { [weak self] in
                    self?.useDoubtful(sample)
                }
            }
        case .audio: handler(.systemAudio(sample))
        case .microphone: handler(.microphone(sample))
        @unknown default: break
        }
    }

    /// Nothing has changed on the screen since, so this is what the window looks like.
    private func useDoubtful(_ sample: CapturedSample) {
        let isLatest = doubtful.withLock { latest in
            guard latest?.buffer === sample.buffer else { return false }
            latest = nil
            return true
        }
        if isLatest, watch?.look() != .doesNotShow { handler(.video(sample, isComplete: true)) }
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
    /// Set for regions and windows, in points relative to the display.
    let sourceRect: CGRect?
    let pixelSize: CGSize
    /// Set for windows.
    let windowPlace: WindowPlace?
    let displays: [WindowLayout.Display]

    /// A window is taken from the picture of its display, which then shows nothing but that window and
    /// `visibleWindowIDs`. `displayID` is the display to take it from; normally the one that shows most of it.
    init(target: CaptureTarget, visibleWindowIDs: [CGWindowID], displayID: CGDirectDisplayID? = nil) async throws {
        let content = try await Self.shareableContent()
        displays = content.displays.map { WindowLayout.Display(id: $0.displayID, frame: $0.frame) }
        let visible = content.windows.filter { visibleWindowIDs.contains($0.windowID) }

        func display(_ id: CGDirectDisplayID) throws -> SCDisplay {
            guard let display = content.displays.first(where: { $0.displayID == id }) else {
                throw RecordingError.targetUnavailable
            }
            return display
        }
        func displayFilter(_ id: CGDirectDisplayID) throws -> SCContentFilter {
            // Leaving out the whole app also covers what opens later, such as menus and tooltips.
            let app = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            if app.isEmpty { log.error("The system does not list this app, so its windows are in the video") }
            return SCContentFilter(display: try display(id), excludingApplications: app, exceptingWindows: visible)
        }

        var place: WindowPlace?
        let area: CGRect?
        let size: CGSize
        switch target {
        case .display(let id):
            filter = try displayFilter(id)
            area = nil
            size = filter.contentRect.size
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }),
                let current = WindowPlace.current(of: id),
                let layout = WindowLayout(window: current.frame, displays: displays, videoSize: current.frame.size)
            else { throw RecordingError.targetUnavailable }
            let others = visible.filter { $0.windowID != id }
            filter = SCContentFilter(display: try display(displayID ?? layout.displayID), including: [window] + others)
            place = current
            area = layout.sourceRect
            size = current.frame.size
        case .region(let id, let rect):
            filter = try displayFilter(id)
            let region = try Self.clampedRegion(rect, displaySize: filter.contentRect.size)
            area = region
            size = region.size
        case .camera:
            throw RecordingError.targetUnavailable
        }
        windowPlace = place
        sourceRect = area
        let scale = CGFloat(filter.pointPixelScale)
        pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        guard pixelSize.width >= 2, pixelSize.height >= 2 else { throw RecordingError.targetUnavailable }
    }

    /// The window by itself, also while it is covered or partly off the screen, without any other window.
    init(windowAlone id: CGWindowID) async throws {
        guard let window = try await Self.shareableContent().windows.first(where: { $0.windowID == id }) else {
            throw RecordingError.targetUnavailable
        }
        filter = SCContentFilter(desktopIndependentWindow: window)
        sourceRect = nil
        windowPlace = nil
        displays = []
        let (size, scale) = (filter.contentRect.size, CGFloat(filter.pointPixelScale))
        pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
        guard pixelSize.width >= 2, pixelSize.height >= 2 else { throw RecordingError.targetUnavailable }
    }

    private static func shareableContent() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw RecordingError.screenRecordingNotPermitted }
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw ScreenCaptureSource.recordingError(error)
        }
    }

    /// Where a window goes in a picture of this size. Nil for other targets.
    func windowLayout(in size: CGSize) -> WindowLayout? {
        windowPlace.flatMap { WindowLayout(window: $0.frame, displays: displays, videoSize: size) }
    }

    /// The part of `rect` on the display, on whole points.
    static func clampedRegion(_ rect: CGRect, displaySize: CGSize) throws -> CGRect {
        let area = rect.standardized.integral.intersection(CGRect(origin: .zero, size: displaySize))
        guard !area.isNull, area.width >= 2, area.height >= 2 else { throw RecordingError.targetUnavailable }
        return area
    }
}
