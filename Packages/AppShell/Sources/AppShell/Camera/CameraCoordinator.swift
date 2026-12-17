import AppKit
import CameraKit
import Observation
import PlatformKit
import UniformTypeIdentifiers

/// Camera pipeline and bubble window.
///
/// One pipeline serves the bubble, the preview in the settings and camera recordings. The camera runs only while one of
/// them needs it.
@MainActor
@Observable
final class CameraCoordinator: FeatureCoordinator {
    enum Status: Equatable {
        /// The camera and its light are off.
        case off
        case starting
        case running
        /// The camera was unplugged; it continues by itself when it comes back.
        case disconnected
        /// There is no camera at all; the first one to appear is used.
        case noCamera
        /// It could not be opened or stopped working. Turning the bubble on again retries.
        case failed
    }

    /// Whether the teacher wants the bubble. Stays true while the camera is unplugged.
    private(set) var isOn = false
    private(set) var status: Status = .off
    private(set) var cameras: [CameraDevice] = []
    /// Whether the picture comes from the screen of a phone on a USB cable.
    private(set) var usesPhone = false
    /// Whether the Portrait effect from Control Center is on, which turns the app's own blur off.
    private(set) var isSystemPortraitActive = false
    /// The teacher's own background, also while another one is in use. Nil while it loads and when the file is gone; see
    /// `isOwnPictureMissing`.
    private(set) var ownPicture: BackgroundImage?
    private(set) var isOwnPictureMissing = false

    let pipeline: CameraPipeline
    @ObservationIgnored private(set) lazy var bubble = BubbleWindowController(
        settings: settings,
        recordedWindows: recordedWindows,
        displays: displays,
        orderFront: orderFront,
        notifications: screenNotifications
    )
    @ObservationIgnored private(set) lazy var access = CameraAccessWindow(
        services: services,
        permissions: permissions,
        orderFront: orderFront
    ) { [weak self] in
        self?.turnOn()
    }
    @ObservationIgnored private lazy var notice = CameraNotice(orderFront: orderFront)

    @ObservationIgnored private lazy var colorPicker = CustomColorPicker()

    /// The services own this object, but work in progress can keep it alive a little longer than them. So it has a
    /// share in what it needs at any time, and reaches the other features only while they exist.
    @ObservationIgnored private(set) weak var services: AppServices?
    @ObservationIgnored let configuration: LaunchConfiguration
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let recordedWindows: RecordedWindows
    @ObservationIgnored private let permissions: PermissionsManager
    @ObservationIgnored private let system: CameraSystem
    /// Tells when displays change.
    @ObservationIgnored private let screenNotifications: NotificationCenter
    @ObservationIgnored private let displays: @MainActor () -> [BubbleDisplay]
    @ObservationIgnored private let orderFront: @MainActor (NSWindow) -> Void

    private struct Choice: Equatable {
        var cameraID: String?
        var resolution: CameraResolution
    }
    /// The setting the running camera was opened for.
    @ObservationIgnored private var opened: Choice?
    /// The chosen camera was not connected, so the automatic one runs in its place.
    @ObservationIgnored private var isSubstitute = false
    /// The setting that failed. It is not tried again until the teacher asks for it.
    @ObservationIgnored private var failed: Choice?
    /// What happened to the camera while it was still being started.
    @ObservationIgnored private var earlyEvent: CameraSourceEvent?
    @ObservationIgnored private let sleepWatcher: SleepWatcher
    private var previews: Set<ObjectIdentifier> = []
    /// What to call when the camera fails, for everyone who shows the whole picture.
    private var fullFrameUsers: [FullFrameUser: @Sendable () -> Void] = [:]
    @ObservationIgnored private var ownPictureURL: URL?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var needsUpdate = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Between `start` and `stop`.
    @ObservationIgnored private var isStarted = false
    /// The bubble is off only because of a review window.
    @ObservationIgnored private var returnsAfterReview = false

    /// Tests pass their own cameras and displays, and an `orderFront` that keeps windows off the screen.
    init(
        services: AppServices,
        system: CameraSystem? = nil,
        displays: @escaping @MainActor () -> [BubbleDisplay] = BubbleDisplay.connected,
        sleepWatcher: SleepWatcher = SleepWatcher(),
        orderFront: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() },
        screenNotifications: NotificationCenter = .default
    ) {
        self.screenNotifications = screenNotifications
        self.services = services
        configuration = services.configuration
        settings = services.settings
        recordedWindows = services.recordedWindows
        permissions = services.permissions
        self.sleepWatcher = sleepWatcher
        let system = system ?? (services.configuration.usesRealCameraAndMicrophone ? .real : .generated)
        self.system = system
        self.displays = displays
        self.orderFront = orderFront
        pipeline = CameraPipeline(source: system.makeSource(nil, .hd720))
    }

    func start() {
        isStarted = true
        services?.hotkeys.setHandler(for: .toggleCamera) { [weak self] in self?.toggle() }
        tasks = [
            Task { [weak self, system] in
                let updates = await Task.detached(priority: .utility) { system.updates() }.value
                for await cameras in updates { self?.camerasChanged(to: cameras) }
            },
            Task { [weak self, events = pipeline.events()] in
                for await event in events { self?.handle(event) }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(
                    named: NSApplication.didBecomeActiveNotification
                ).map({ _ in () }) {
                    self?.permissions.refresh()
                }
            },
        ]
        sleepWatcher.onChange = { [weak self] in
            self?.syncBubble()
            self?.update()
        }
        sleepWatcher.start()
        observeChanges(of: self) { if $0.isStarted { $0.applyEffect() } }
        observeChanges(of: self) {
            guard $0.isStarted else { return }
            _ = (
                $0.isOn, $0.previews, $0.isFullFrame, $0.needsAccess, $0.settings.cameraID,
                $0.settings.usesHighQualityCamera
            )
        } then: {
            $0.update()
        }
    }

    func stop() {
        for task in tasks { task.cancel() }
        tasks = []
        isStarted = false
        sleepWatcher.stop()
        isOn = false
        bubble.hide()
        notice.hide()
        access.close()
        colorPicker.close()
        // Quitting turns the camera off in any case; this is for the moment until then.
        update()
    }

    // MARK: On and off

    /// Shows or hides the bubble, as its shortcut does.
    func toggle() {
        // It could not be seen, and the camera stays on in any case.
        guard !isFullFrame else { return }
        returnsAfterReview = false
        if isOn { turnOff() } else { turnOn() }
    }

    /// Takes the bubble, which lies above all windows, away from a recording that is being reviewed.
    func stepAside() {
        guard isOn else { return }
        returnsAfterReview = true
        turnOff()
    }

    /// The review is over, or the next recording starts.
    func comeBack() {
        guard returnsAfterReview else { return }
        returnsAfterReview = false
        turnOn()
    }

    /// Shows the bubble, after asking for camera permission if that is needed.
    func turnOn() {
        guard !isOn else { return }
        permissions.refresh()
        if needsAccess {
            access.show()
            return
        }
        access.close()
        sleepWatcher.noticePresence()
        failed = nil
        isOn = true
        update()
    }

    /// Hides the bubble and turns the camera off.
    func turnOff() {
        isOn = false
        notice.hide()
        syncBubble()
        update()
    }

    var needsAccess: Bool { system.needsPermission && permissions.status(for: .camera) != .granted }

    /// Keeps the camera on for a preview that is on screen.
    func addPreview(_ preview: AnyObject) {
        failed = nil
        previews.insert(ObjectIdentifier(preview))
    }
    func removePreview(_ preview: AnyObject) { previews.remove(ObjectIdentifier(preview)) }

    // MARK: Full frame

    struct FullFrameUser: Hashable, Sendable { fileprivate let id = UUID() }

    /// Whether the whole camera picture is recorded, or previewed for that. The bubble is hidden meanwhile.
    var isFullFrame: Bool { !fullFrameUsers.isEmpty }

    /// Turns the camera on for a video of the whole picture, until `endFullFrame`. A removed background is replaced by the
    /// chosen one, since there is nothing behind it. `onFailure` is called if the camera can't be opened or stops working.
    func beginFullFrame(onFailure: @escaping @Sendable () -> Void = {}) -> FullFrameUser {
        let user = FullFrameUser()
        failed = nil
        fullFrameUsers[user] = onFailure
        sleepWatcher.noticePresence()
        // At once, so that the first picture is already right.
        applyEffect()
        syncBubble()
        update()
        return user
    }

    /// Safe to call more than once.
    func endFullFrame(_ user: FullFrameUser) {
        guard fullFrameUsers.removeValue(forKey: user) != nil, !isFullFrame else { return }
        applyEffect()
        update()
    }

    /// Whether any camera is connected. Can take a moment.
    func hasCamera() async -> Bool { await Task.detached { [system] in !system.available().isEmpty }.value }

    /// After `Status.failed`.
    func retry() {
        failed = nil
        update()
    }

    // MARK: Running the camera

    /// Brings the camera in line with what is wanted. Changes that arrive while the camera is being opened are handled
    /// right after, so it is never started and stopped at the same time.
    private func update() {
        needsUpdate = true
        guard worker == nil else { return }
        worker = Task {
            while needsUpdate {
                needsUpdate = false
                await updateOnce()
            }
            worker = nil
        }
    }

    private func updateOnce() async {
        guard isStarted else { return await pipeline.stop() }
        let choice = Choice(
            cameraID: settings.cameraID,
            resolution: settings.usesHighQualityCamera ? .hd1080 : .hd720
        )
        if failed == choice {
            // Stays visible as failed, also after the bubble is gone.
            await pipeline.stop()
            isSystemPortraitActive = false
            return
        }
        guard !sleepWatcher.isAway, isOn || ((!previews.isEmpty || isFullFrame) && !needsAccess) else {
            opened = nil
            failed = nil
            usesPhone = false
            if status != .off {
                await pipeline.stop()
                isSystemPortraitActive = false
                status = .off
            }
            syncBubble()
            return
        }
        if opened == choice, !(isSubstitute && isConnected(choice)) {
            syncBubble()
            return
        }
        let hadNoCamera = status == .noCamera
        status = .starting
        opened = nil
        await pipeline.stop()
        cameras = await Task.detached { [system] in system.available() }.value
        do {
            guard !cameras.isEmpty else { throw CameraSourceError.cameraNotFound }
            // A camera that stayed at school should not mean no camera at home.
            isSubstitute = choice.cameraID != nil && !isConnected(choice)
            let wanted = isSubstitute ? nil : choice.cameraID
            // macOS never picks a phone by itself, not even if there is nothing else.
            let onlyPhone = cameras.allSatisfy { $0.kind == .phone } ? cameras.first : nil
            let camera = cameras.first { $0.id == wanted } ?? onlyPhone
            usesPhone = camera?.kind == .phone
            applyPhoneFraming()
            try await pipeline.setSource(system.makeSource(camera?.id ?? wanted, choice.resolution))
            earlyEvent = nil
            try await pipeline.start()
            opened = choice
            isSystemPortraitActive = pipeline.isSystemPortraitActive
            status = .running
            if let earlyEvent { handle(earlyEvent) }
        } catch CameraSourceError.cameraNotFound {
            status = .noCamera
            if isOn && !isFullFrame && !hadNoCamera {
                show(.init("No camera found. The bubble appears when you connect one.", icon: "video.slash"))
            }
        } catch CameraSourceError.notAuthorized {
            status = .off
            guard isStarted else { return }
            permissions.refresh()
            if isOn {
                isOn = false
                access.show()
            }
        } catch {
            fail(choice)
        }
        syncBubble()
    }

    private func isConnected(_ choice: Choice) -> Bool { cameras.contains { $0.id == choice.cameraID } }

    private func camerasChanged(to cameras: [CameraDevice]) {
        self.cameras = cameras
        // The first camera at all, or the chosen one in place of its substitute.
        if (status == .noCamera && !cameras.isEmpty) || isSubstitute { update() }
    }

    private func handle(_ event: CameraSourceEvent) {
        isSystemPortraitActive = pipeline.isSystemPortraitActive
        switch event {
        case .systemPortraitChanged: break
        case .disconnected:
            guard opened != nil else {
                earlyEvent = event
                return
            }
            status = .disconnected
            if isOn && !isFullFrame {
                show(.init("Camera disconnected. The bubble returns when you reconnect it.", icon: "video.slash"))
            }
        case .reconnected:
            guard opened != nil else {
                earlyEvent = nil
                return
            }
            status = .running
            notice.hide()
        case .failed:
            guard let opened else {
                earlyEvent = event
                return
            }
            self.opened = nil
            fail(opened)
            update()
        }
        syncBubble()
    }

    private func fail(_ choice: Choice) {
        log.error("The camera failed")
        failed = choice
        status = .failed
        for onFailure in fullFrameUsers.values { onFailure() }
        guard isOn else { return }
        isOn = false
        guard !isFullFrame else { return }
        show(
            .init("The camera stopped working. Check it, then show the bubble again.", icon: "exclamationmark.triangle")
        )
    }

    private func syncBubble() {
        // While another camera opens, the bubble stays where it is.
        let isShown =
            isOn && !isFullFrame && !sleepWatcher.isAway
            && (status == .running || (status == .starting && bubble.isShown))
        if isShown { bubble.show(pipeline) } else { bubble.hide() }
    }

    private func show(_ message: CameraNotice.Message) { notice.show(message, on: bubble.currentDisplay) }

    // MARK: Settings

    private func applyEffect() {
        pipeline.isMirrored = settings.mirrorsCamera
        // A new mask for every picture also follows quick movements more closely.
        pipeline.maskInterval = settings.usesHighQualityCamera ? .everyFrame : .everySecondFrame
        pipeline.hasFineEdges = settings.usesHighQualityCamera
        pipeline.outline = settings.outlineChoice.map {
            let color = settings.cameraOutlineColor
            return PersonOutline(style: $0, red: color.red, green: color.green, blue: color.blue)
        }
        applyPhoneFraming()
        loadOwnPicture()
        pipeline.effect =
            switch settings.backgroundMode {
            case .none: .none
            case .blur: .blur(strength: settings.blurStrength)
            case .remove where isFullFrame: .replace(replacement)
            case .remove: .remove
            case .replace: .replace(replacement)
            }
    }

    private func applyPhoneFraming() {
        let resolution: CameraResolution = settings.usesHighQualityCamera ? .hd1080 : .hd720
        pipeline.phoneFraming =
            usesPhone ? PhoneFraming(quarterTurns: settings.phoneQuarterTurns, resolution: resolution) : nil
    }

    /// Whether to offer what only matters for a phone, also while the camera is off.
    var offersPhoneOptions: Bool {
        usesPhone || cameras.contains { $0.id == settings.cameraID && $0.kind == .phone }
    }

    private var replacement: BackgroundReplacement {
        // Not the plain camera picture: whoever replaces the room does not want it to be seen.
        let fallback = BackgroundReplacement.builtIn(.calmGradient)
        switch settings.backgroundReplacement {
        case .color(let color): return .color(red: color.red, green: color.green, blue: color.blue)
        case .builtIn(let name): return BuiltInBackground(rawValue: name).map { .builtIn($0) } ?? fallback
        case .image: return ownPicture.map { .image($0) } ?? fallback
        }
    }

    private var ownPictureFolder: URL {
        configuration.applicationSupportFolder.appending(path: "Camera Background")
    }

    private func loadOwnPicture() {
        let url: URL
        if case .image(let chosen) = settings.backgroundReplacement {
            url = chosen
        } else if ownPictureURL == nil,
            let kept = try? FileManager.default.contentsOfDirectory(
                at: ownPictureFolder,
                includingPropertiesForKeys: nil
            ).first
        {
            // Chosen some time ago; offered again next to the other backgrounds.
            url = kept
        } else {
            return
        }
        guard url != ownPictureURL else { return }
        ownPictureURL = url
        ownPicture = nil
        isOwnPictureMissing = false
        Task { [weak self] in
            let image = await Task.detached { BackgroundPicture.load(url) }.value
            guard let self, url == ownPictureURL else { return }
            ownPicture = image.map(BackgroundImage.init)
            isOwnPictureMissing = image == nil
        }
    }

    /// Puts the picture chosen earlier behind the teacher again.
    func reuseOwnPicture() {
        if let ownPictureURL { settings.backgroundReplacement = .image(ownPictureURL) }
    }

    /// Lets the teacher pick a picture file as background.
    func chooseOwnPicture() {
        services?.annotation.uncoverWindows()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture to show behind you."
        panel.prompt = "Use Picture"
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.useOwnPicture(url) }
        }
    }

    /// Lets the teacher pick the color behind them.
    func chooseColor() {
        colorPicker.show(settings.replacementColor) { [weak self] in
            self?.settings.backgroundReplacement = .color($0)
        }
    }

    /// Keeps a copy of the picture and shows it behind the teacher.
    func useOwnPicture(_ original: URL) async {
        let folder = ownPictureFolder
        let copy = await Task.detached { try? BackgroundPicture.keep(original, in: folder) }.value
        guard let copy else {
            isOwnPictureMissing = true
            return
        }
        settings.backgroundReplacement = .image(copy)
        settings.backgroundMode = .replace
    }
}
