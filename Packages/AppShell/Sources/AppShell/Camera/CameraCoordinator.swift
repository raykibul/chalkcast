import AppKit
import CameraKit
import Observation
import PlatformKit
import UniformTypeIdentifiers

/// Camera pipeline and bubble window.
///
/// One pipeline serves the bubble and the preview in the settings. The camera runs only while one of them is on screen.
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
    /// Whether the Portrait effect from Control Center is on, which turns the app's own blur off.
    private(set) var isSystemPortraitActive = false
    /// The teacher's own background, also while another one is in use. Nil while it loads and when the file is gone; see
    /// `isOwnPictureMissing`.
    private(set) var ownPicture: BackgroundImage?
    private(set) var isOwnPictureMissing = false

    let pipeline: CameraPipeline
    @ObservationIgnored private(set) lazy var bubble = BubbleWindowController(
        settings: services.settings,
        displays: displays,
        orderFront: orderFront
    )
    @ObservationIgnored private(set) lazy var access = CameraAccessWindow(
        services: services,
        orderFront: orderFront
    ) { [weak self] in
        self?.turnOn()
    }
    @ObservationIgnored private lazy var notice = CameraNotice(
        exclusions: services.captureExclusions,
        orderFront: orderFront
    )

    @ObservationIgnored private unowned let services: AppServices
    @ObservationIgnored private let system: CameraSystem
    @ObservationIgnored private let displays: @MainActor () -> [BubbleDisplay]
    @ObservationIgnored private let orderFront: @MainActor (NSWindow) -> Void

    private struct Opened: Equatable { var cameraID: String? }
    /// The setting the running camera was opened for.
    @ObservationIgnored private var opened: Opened?
    /// The camera went away while it was still being started.
    @ObservationIgnored private var isInterrupted = false
    private var previews: Set<ObjectIdentifier> = []
    @ObservationIgnored private var ownPictureURL: URL?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var needsUpdate = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var followers: [Follower] = []

    /// Tests pass their own cameras and displays, and an `orderFront` that keeps windows off the screen.
    init(
        services: AppServices,
        system: CameraSystem? = nil,
        displays: @escaping @MainActor () -> [BubbleDisplay] = BubbleDisplay.connected,
        orderFront: @escaping @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }
    ) {
        self.services = services
        let system = system ?? (services.configuration.usesRealCameraAndMicrophone ? .real : .generated)
        self.system = system
        self.displays = displays
        self.orderFront = orderFront
        pipeline = CameraPipeline(source: system.makeSource(nil))
    }

    func start() {
        services.hotkeys.setHandler(for: .toggleCamera) { [weak self] in self?.toggle() }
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
                    self?.services.permissions.refresh()
                }
            },
        ]
        followers = [
            Follower { [weak self] in self?.applyEffect() },
            Follower { [weak self] in
                guard let self else { return }
                _ = (isOn, previews, needsAccess, services.settings.cameraID)
                update()
            },
        ]
    }

    func stop() {
        for task in tasks { task.cancel() }
        tasks = []
        followers = []
        isOn = false
        bubble.hide()
        notice.hide()
        access.close()
        // Quitting turns the camera off in any case; this is for the moment until then.
        update()
    }

    func selfTest(_ test: SelfTest) async throws { try await runSelfTest(test, services: services) }

    // MARK: On and off

    /// Shows or hides the bubble, as ⌥⌘C does.
    func toggle() {
        if isOn { turnOff() } else { turnOn() }
    }

    /// Shows the bubble, after asking for camera permission if that is needed.
    func turnOn() {
        guard !isOn else { return }
        services.permissions.refresh()
        if needsAccess {
            // The drawing overlay would catch the clicks meant for the question.
            if services.state.annotationMode == .draw { services.state.setAnnotationMode(.pointer) }
            access.show()
            return
        }
        access.close()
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

    var needsAccess: Bool { system.needsPermission && services.permissions.status(for: .camera) != .granted }

    /// Keeps the camera on for a preview that is on screen.
    func addPreview(_ preview: AnyObject) { previews.insert(ObjectIdentifier(preview)) }
    func removePreview(_ preview: AnyObject) { previews.remove(ObjectIdentifier(preview)) }

    /// After `Status.failed`.
    func retry() { update() }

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
        guard isOn || (!previews.isEmpty && !needsAccess) else {
            if status != .off {
                await pipeline.stop()
                opened = nil
                isSystemPortraitActive = false
                status = .off
            }
            syncBubble()
            return
        }
        let choice = Opened(cameraID: services.settings.cameraID)
        if opened == choice {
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
            let isConnected = cameras.contains { $0.id == choice.cameraID }
            try await pipeline.setSource(system.makeSource(isConnected ? choice.cameraID : nil))
            isInterrupted = false
            try await pipeline.start()
            opened = choice
            isSystemPortraitActive = pipeline.isSystemPortraitActive
            status = isInterrupted ? .disconnected : .running
        } catch CameraSourceError.cameraNotFound {
            status = .noCamera
            if isOn && !hadNoCamera {
                show(.init("No camera found. The bubble appears when you connect one.", icon: "video.slash"))
            }
        } catch CameraSourceError.notAuthorized {
            status = .off
            services.permissions.refresh()
            if isOn {
                isOn = false
                access.show()
            }
        } catch {
            fail()
        }
        syncBubble()
    }

    private func camerasChanged(to cameras: [CameraDevice]) {
        self.cameras = cameras
        if status == .noCamera, !cameras.isEmpty { update() }
    }

    private func handle(_ event: CameraSourceEvent) {
        isSystemPortraitActive = pipeline.isSystemPortraitActive
        switch event {
        case .systemPortraitChanged: break
        case .disconnected:
            isInterrupted = true
            guard opened != nil else { return }
            status = .disconnected
            if isOn {
                show(.init("Camera disconnected. The bubble returns when you reconnect it.", icon: "video.slash"))
            }
        case .reconnected:
            isInterrupted = false
            guard opened != nil else { return }
            status = .running
            notice.hide()
        case .failed:
            guard opened != nil else { return }
            opened = nil
            fail()
        }
        syncBubble()
    }

    private func fail() {
        log.error("The camera failed")
        status = .failed
        guard isOn else { return }
        isOn = false
        show(
            .init("The camera stopped working. Check it, then show the bubble again.", icon: "exclamationmark.triangle")
        )
    }

    private func syncBubble() {
        // While another camera opens, the bubble stays where it is.
        let isShown = isOn && (status == .running || (status == .starting && bubble.isShown))
        if isShown { bubble.show(pipeline) } else { bubble.hide() }
    }

    private func show(_ message: CameraNotice.Message) { notice.show(message, on: bubble.currentDisplay) }

    // MARK: Settings

    private func applyEffect() {
        let settings = services.settings
        pipeline.isMirrored = settings.mirrorsCamera
        loadOwnPicture()
        pipeline.effect =
            switch settings.backgroundMode {
            case .none: .none
            case .blur: .blur(strength: settings.blurStrength)
            case .remove: .remove
            case .replace: .replace(replacement)
            }
    }

    private var replacement: BackgroundReplacement {
        // Not the plain camera picture: whoever replaces the room does not want it to be seen.
        let fallback = BackgroundReplacement.builtIn(.calmGradient)
        switch services.settings.backgroundReplacement {
        case .color(let color): return .color(red: color.red, green: color.green, blue: color.blue)
        case .builtIn(let name): return BuiltInBackground(rawValue: name).map { .builtIn($0) } ?? fallback
        case .image: return ownPicture.map { .image($0) } ?? fallback
        }
    }

    private var ownPictureFolder: URL {
        services.configuration.applicationSupportFolder.appending(path: "Camera Background")
    }

    private func loadOwnPicture() {
        let url: URL
        if case .image(let chosen) = services.settings.backgroundReplacement {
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
        Task {
            let image = await Task.detached { BackgroundPicture.load(url) }.value
            guard url == ownPictureURL else { return }
            ownPicture = image.map(BackgroundImage.init)
            isOwnPictureMissing = image == nil
        }
    }

    /// Puts the picture chosen earlier behind the teacher again.
    func reuseOwnPicture() {
        if let ownPictureURL { services.settings.backgroundReplacement = .image(ownPictureURL) }
    }

    /// Lets the teacher pick a picture file as background.
    func chooseOwnPicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture to show behind you."
        panel.prompt = "Use Picture"
        NSApp.activate()
        panel.begin { [weak self] response in
            self?.services.captureExclusions.remove(panel)
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.useOwnPicture(url) }
        }
        services.captureExclusions.add(panel)
    }

    /// Keeps a copy of the picture and shows it behind the teacher.
    func useOwnPicture(_ original: URL) async {
        let folder = ownPictureFolder
        let copy = await Task.detached { try? BackgroundPicture.keep(original, in: folder) }.value
        guard let copy else {
            isOwnPictureMissing = true
            return
        }
        services.settings.backgroundReplacement = .image(copy)
        services.settings.backgroundMode = .replace
    }
}

/// Runs a closure now and again after anything observable it read has changed, until it is released.
@MainActor
final class Follower {
    private let apply: @MainActor () -> Void

    init(_ apply: @escaping @MainActor () -> Void) {
        self.apply = apply
        run()
    }

    private func run() {
        withObservationTracking(apply) { [weak self] in
            Task { @MainActor in self?.run() }
        }
    }
}
