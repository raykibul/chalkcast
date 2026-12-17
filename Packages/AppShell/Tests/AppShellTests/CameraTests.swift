import AppKit
import CameraKit
import CoreMedia
import Foundation
import PlatformKit
import Synchronization
import Testing

@testable import AppShell

/// A camera that is unplugged and plugged back in by the test.
final class FakeCamera: CameraFrameSource {
    typealias EventHandler = @Sendable (CameraSourceEvent) -> Void

    let id: String?
    let resolution: CameraResolution
    let error: CameraSourceError?
    /// Sent before `start` returns.
    let earlyEvent: CameraSourceEvent?
    private let handler = Mutex<EventHandler?>(nil)
    private let pictures = SyntheticFrameSource(content: .emptyRoom, width: 320, height: 180)

    init(
        id: String?,
        resolution: CameraResolution,
        error: CameraSourceError?,
        earlyEvent: CameraSourceEvent?
    ) {
        self.id = id
        self.resolution = resolution
        self.earlyEvent = earlyEvent
        self.error = error
    }

    var isRunning: Bool { handler.withLock { $0 != nil } }

    func start(
        on queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onEvent: @escaping EventHandler
    ) throws {
        if let error { throw error }
        handler.withLock { $0 = onEvent }
        try pictures.start(on: queue, onFrame: onFrame, onEvent: { _ in })
        if let earlyEvent {
            onEvent(earlyEvent)
            // Long enough for the app to hear about it first.
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    func stop() {
        pictures.stop()
        handler.withLock { $0 = nil }
    }
    func send(_ event: CameraSourceEvent) { handler.withLock { $0 }?(event) }
}

/// The cameras of a Mac that does not exist.
final class FakeHardware: Sendable {
    struct State {
        var cameras = [
            CameraDevice(id: "built-in", name: "Built-in", kind: .builtIn),
            CameraDevice(id: "usb", name: "USB", kind: .external),
        ]
        var error: CameraSourceError?
        var earlyEvent: CameraSourceEvent?
        var opened: [FakeCamera] = []
        var listener: AsyncStream<[CameraDevice]>.Continuation?
    }

    let state = Mutex(State())

    var current: FakeCamera? { state.withLock { $0.opened.last } }
    var runningCount: Int { state.withLock { $0.opened.filter(\.isRunning).count } }

    func connect(_ cameras: [CameraDevice]) {
        state.withLock {
            $0.cameras = cameras
            $0.listener?.yield(cameras)
        }
    }

    func system(needsPermission: Bool) -> CameraSystem {
        CameraSystem(
            needsPermission: needsPermission,
            available: { [self] in state.withLock { $0.cameras } },
            updates: { [self] in
                let (stream, continuation) = AsyncStream.makeStream(of: [CameraDevice].self)
                state.withLock {
                    $0.listener = continuation
                    continuation.yield($0.cameras)
                }
                return stream
            },
            makeSource: { [self] id, resolution in
                state.withLock {
                    let camera = FakeCamera(
                        id: id,
                        resolution: resolution,
                        error: $0.error,
                        earlyEvent: $0.earlyEvent
                    )
                    $0.opened.append(camera)
                    return camera
                }
            }
        )
    }
}

@MainActor
final class FakePermissions: PermissionProvider {
    var camera: SystemAuthorization
    var microphone = SystemAuthorization.notDetermined
    var answer: SystemAuthorization = .granted
    private(set) var requests: [Permission] = []
    private(set) var openedSettings: [Permission] = []

    init(camera: SystemAuthorization) { self.camera = camera }

    func authorization(for permission: Permission) -> SystemAuthorization {
        switch permission {
        case .camera: camera
        case .microphone: microphone
        case .screenRecording: .notDetermined
        }
    }
    func requestAccess(to permission: Permission) async {
        requests.append(permission)
        if camera == .notDetermined { camera = answer }
    }
    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }
}

/// The camera feature in a sandbox, with fake cameras and displays, and windows that stay off the screen.
@MainActor
final class CameraFixture {
    static let laptop = BubbleDisplay(
        uuid: "laptop",
        screen: .init(
            frame: .init(x: 0, y: 0, width: 1440, height: 900),
            visibleFrame: .init(x: 0, y: 0, width: 1440, height: 870)
        )
    )
    static let projector = BubbleDisplay(
        uuid: "projector",
        screen: .init(
            frame: .init(x: -1920, y: 100, width: 1920, height: 1080),
            visibleFrame: .init(x: -1920, y: 100, width: 1920, height: 1080)
        )
    )

    private let sandbox: Sandbox
    var folder: URL { sandbox.folder }
    /// Stand in for the Mac's notifications about sleep and the screen lock.
    let workspace = NotificationCenter()
    let session = NotificationCenter()
    /// Every fixture has its own, or tests that run at the same time would move each other's bubbles.
    let screens = NotificationCenter()
    var isLocked = false
    let hardware = FakeHardware()
    let permissions: FakePermissions
    let services: AppServices
    var displays = [laptop]
    private(set) lazy var camera = CameraCoordinator(
        services: services,
        system: hardware.system(needsPermission: true),
        displays: { [unowned self] in displays },
        sleepWatcher: SleepWatcher(workspace: workspace, session: session) { [unowned self] in isLocked },
        orderFront: { _ in },
        screenNotifications: screens
    )

    var settings: SettingsStore { services.settings }
    var bubble: BubbleWindowController { camera.bubble }

    init(permission: SystemAuthorization = .granted) throws {
        sandbox = try Sandbox()
        permissions = FakePermissions(camera: permission)
        services = AppServices(
            configuration: sandbox.configuration,
            permissionProvider: permissions
        )
        camera.start()
    }

    func finish() { camera.stop() }

    func changeDisplays() {
        screens.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func show() async {
        camera.turnOn()
        #expect(await eventually { self.bubble.isShown && self.camera.status == .running })
    }

    /// Picks the bubble up in its middle and lets it go `offset` further.
    func drag(by offset: CGSize) async {
        let frame = bubble.panel.frame
        await grab(CGPoint(x: frame.midX, y: frame.midY), by: offset)
    }

    func grab(_ point: CGPoint, by offset: CGSize) async {
        let frame = bubble.panel.frame
        #expect(
            await eventually { self.bubble.picture.isVisible(at: CGPoint(x: frame.width / 2, y: frame.height / 2)) }
        )
        bubble.pointerDown(at: point)
        bubble.pointerDragged(to: CGPoint(x: point.x + offset.width / 2, y: point.y + offset.height / 2))
        bubble.pointerUp(at: CGPoint(x: point.x + offset.width, y: point.y + offset.height))
    }
}

@MainActor
@Suite struct CameraCoordinatorTests {
    @Test func theShortcutTurnsTheCameraOnAndReallyOff() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        #expect(fixture.hardware.runningCount == 0)
        fixture.services.hotkeys.trigger(.toggleCamera)
        #expect(await eventually { fixture.bubble.isShown })
        #expect(fixture.hardware.runningCount == 1)
        #expect(fixture.services.recordedWindows.windowIDs.contains(CGWindowID(fixture.bubble.panel.windowNumber)))

        fixture.services.hotkeys.trigger(.toggleCamera)
        #expect(!fixture.bubble.isShown)
        #expect(await eventually { fixture.hardware.runningCount == 0 && fixture.camera.status == .off })
    }

    @Test func theBubbleHidesWhileTheWholePictureIsUsed() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()

        let first = fixture.camera.beginFullFrame()
        #expect(!fixture.bubble.isShown)
        fixture.camera.toggle()
        #expect(fixture.camera.isOn, "nobody could see what the shortcut does")
        // The next one can begin before the last one has ended.
        let second = fixture.camera.beginFullFrame()
        fixture.camera.endFullFrame(first)
        fixture.camera.endFullFrame(first)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.camera.isFullFrame && !fixture.bubble.isShown)

        fixture.camera.endFullFrame(second)
        #expect(await eventually { fixture.bubble.isShown })
        #expect(fixture.hardware.runningCount == 1)
    }

    /// Without a camera, because the effects of several running at once can crash Vision.
    @Test func aRemovedBackgroundIsReplacedInTheWholePicture() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.hardware.connect([])
        fixture.settings.backgroundReplacement = .color(SettingsColor(red: 1, green: 0, blue: 0))
        fixture.settings.backgroundMode = .remove
        #expect(await eventually { fixture.camera.pipeline.effect == .remove })
        let user = fixture.camera.beginFullFrame()
        #expect(fixture.camera.pipeline.effect == .replace(.color(red: 1, green: 0, blue: 0)))
        fixture.settings.backgroundMode = .blur
        #expect(await eventually { if case .blur = fixture.camera.pipeline.effect { true } else { false } })
        fixture.settings.backgroundMode = .remove
        fixture.camera.endFullFrame(user)
        #expect(await eventually { fixture.camera.pipeline.effect == .remove })
    }

    @Test func theWholePictureNeedsNoBubble() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let failures = Mutex(0)
        let user = fixture.camera.beginFullFrame { failures.withLock { $0 += 1 } }
        #expect(await eventually { fixture.camera.status == .running && fixture.hardware.runningCount == 1 })
        #expect(!fixture.bubble.isShown && !fixture.camera.isOn)
        fixture.hardware.current?.send(.failed)
        #expect(await eventually { fixture.camera.status == .failed })
        #expect(failures.withLock { $0 } == 1)
        fixture.camera.endFullFrame(user)
        #expect(await eventually { fixture.hardware.runningCount == 0 })

        let next = fixture.camera.beginFullFrame()
        #expect(await eventually { fixture.camera.status == .running })
        fixture.camera.endFullFrame(next)
        #expect(await eventually { fixture.camera.status == .off && fixture.hardware.runningCount == 0 })
    }

    @Test func quickTogglingEndsInTheLastState() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        for _ in 0..<7 {
            fixture.camera.toggle()
            await Task.yield()
        }
        #expect(await eventually { fixture.bubble.isShown && fixture.camera.status == .running })
        for _ in 0..<5 { fixture.camera.toggle() }
        #expect(await eventually { fixture.camera.status == .off && fixture.hardware.runningCount == 0 })
        #expect(!fixture.bubble.isShown)
    }

    @Test func unpluggingHidesTheBubbleUntilTheCameraIsBack() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.hardware.current?.send(.disconnected)
        #expect(await eventually { !fixture.bubble.isShown })
        #expect(fixture.camera.isOn && fixture.camera.status == .disconnected)
        fixture.hardware.current?.send(.reconnected)
        #expect(await eventually { fixture.bubble.isShown && fixture.camera.status == .running })

        // Hidden by hand meanwhile: it must not jump back.
        fixture.hardware.current?.send(.disconnected)
        #expect(await eventually { fixture.camera.status == .disconnected })
        let camera = fixture.hardware.current
        fixture.camera.turnOff()
        camera?.send(.reconnected)
        #expect(await eventually { fixture.camera.status == .off && fixture.hardware.runningCount == 0 })
        #expect(!fixture.bubble.isShown)
    }

    @Test func aFailingCameraIsSwitchedOffAndCanBeRetried() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.hardware.current?.send(.failed)
        #expect(await eventually { !fixture.camera.isOn && !fixture.bubble.isShown })
        #expect(await eventually { fixture.hardware.runningCount == 0 })
        await fixture.show()
        #expect(fixture.hardware.runningCount == 1)
    }

    @Test func startsWithTheFirstCameraThatAppears() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let usb = CameraDevice(id: "usb", name: "USB", kind: .external)
        fixture.hardware.connect([])
        fixture.camera.turnOn()
        #expect(await eventually { fixture.camera.status == .noCamera })
        #expect(!fixture.bubble.isShown && fixture.camera.isOn)
        fixture.hardware.connect([usb])
        #expect(await eventually { fixture.bubble.isShown })
    }

    @Test func switchesCamerasLiveAndFallsBackWhenTheChosenOneIsMissing() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.settings.cameraID = "left at school"
        await fixture.show()
        #expect(fixture.hardware.current?.id == nil)
        fixture.settings.cameraID = "usb"
        #expect(await eventually { fixture.hardware.current?.id == "usb" && fixture.camera.status == .running })
        #expect(fixture.hardware.runningCount == 1 && fixture.bubble.isShown)
    }

    @Test func highQualityReopensTheSameCameraWithALargerPicture() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let (hardware, camera) = (fixture.hardware, fixture.camera)
        fixture.settings.cameraID = "usb"
        await fixture.show()
        #expect(hardware.current?.resolution == .hd720)
        #expect(camera.pipeline.maskInterval == .everySecondFrame && !camera.pipeline.hasFineEdges)

        fixture.settings.usesHighQualityCamera = true
        #expect(await eventually { hardware.current?.resolution == .hd1080 && camera.status == .running })
        #expect(hardware.current?.id == "usb" && hardware.runningCount == 1 && fixture.bubble.isShown)
        #expect(camera.pipeline.maskInterval == .everyFrame && camera.pipeline.hasFineEdges)

        fixture.settings.usesHighQualityCamera = false
        #expect(await eventually { hardware.current?.resolution == .hd720 && camera.status == .running })
        #expect(hardware.runningCount == 1 && !camera.pipeline.hasFineEdges)
    }

    @Test func aPhoneOnACableIsFramedAndTurned() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let (settings, camera, hardware) = (fixture.settings, fixture.camera, fixture.hardware)
        let builtIn = CameraDevice(id: "built-in", name: "Built-in", kind: .builtIn)
        let phone = CameraDevice(id: "phone", name: "iPhone (USB)", kind: .phone)
        hardware.connect([builtIn, phone])
        await fixture.show()
        #expect(!camera.offersPhoneOptions && camera.pipeline.phoneFraming == nil)

        settings.cameraID = "phone"
        #expect(await eventually { hardware.current?.id == "phone" && camera.status == .running })
        #expect(camera.offersPhoneOptions)
        #expect(camera.pipeline.phoneFraming == PhoneFraming(quarterTurns: 0, resolution: .hd720))
        let count = hardware.state.withLock { $0.opened.count }
        settings.phoneQuarterTurns += 1
        #expect(await eventually { camera.pipeline.phoneFraming?.quarterTurns == 1 })
        #expect(hardware.state.withLock { $0.opened.count } == count, "turning does not interrupt the picture")

        settings.cameraID = nil
        #expect(await eventually { hardware.current?.id == nil && camera.status == .running })
        #expect(!camera.offersPhoneOptions && camera.pipeline.phoneFraming == nil)

        // A Mac without a camera of its own uses the phone without being told.
        camera.turnOff()
        #expect(await eventually { camera.status == .off })
        hardware.connect([phone])
        await fixture.show()
        #expect(hardware.current?.id == "phone" && camera.pipeline.phoneFraming != nil)
    }

    @Test func theChosenCameraReplacesItsSubstituteWhenItIsConnected() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let (builtIn, usb) = (
            CameraDevice(id: "built-in", name: "Built-in", kind: .builtIn),
            CameraDevice(id: "usb", name: "USB", kind: .external)
        )
        fixture.hardware.connect([builtIn])
        fixture.settings.cameraID = "usb"
        await fixture.show()
        #expect(fixture.hardware.current?.id == nil)
        fixture.hardware.connect([builtIn, usb])
        #expect(await eventually { fixture.hardware.current?.id == "usb" && fixture.camera.status == .running })
        #expect(fixture.bubble.isShown && fixture.hardware.runningCount == 1)

        // Another camera coming or going leaves the chosen one alone.
        let count = fixture.hardware.state.withLock { $0.opened.count }
        fixture.hardware.connect([usb])
        #expect(await eventually { fixture.camera.cameras == [usb] })
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.hardware.state.withLock { $0.opened.count } == count)
    }

    @Test func aFailureWhileStartingIsNoticed() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.hardware.state.withLock { $0.earlyEvent = .failed }
        fixture.camera.turnOn()
        #expect(await eventually { fixture.camera.status == .failed })
        #expect(await eventually { fixture.hardware.runningCount == 0 })
        #expect(!fixture.camera.isOn && !fixture.bubble.isShown)
    }

    @Test func aFailureStaysVisibleUntilTheNextAttempt() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.hardware.current?.send(.failed)
        #expect(await eventually { fixture.camera.status == .failed && fixture.hardware.runningCount == 0 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.camera.status == .failed && fixture.camera.statusDescription != nil)
        await fixture.show()
        #expect(fixture.camera.statusDescription == nil)
    }

    // MARK: Sleep and screen lock

    @Test func lockingTheScreenTurnsTheCameraOffUntilItIsUnlocked() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.session.post(name: .init("com.apple.screenIsLocked"), object: nil)
        #expect(!fixture.bubble.isShown)
        #expect(await eventually { fixture.hardware.runningCount == 0 && fixture.camera.status == .off })
        #expect(fixture.camera.isOn)
        fixture.session.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        #expect(await eventually { fixture.bubble.isShown && fixture.camera.status == .running })
    }

    @Test func afterSleepTheCameraWaitsForTheScreenToBeUnlocked() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(await eventually { fixture.hardware.runningCount == 0 })
        let count = fixture.hardware.state.withLock { $0.opened.count }
        fixture.isLocked = true
        fixture.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.hardware.state.withLock { $0.opened.count } == count && !fixture.bubble.isShown)
        fixture.session.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        #expect(await eventually { fixture.bubble.isShown })
    }

    @Test func aBubbleThatWasOffStaysOffAfterSleep() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        fixture.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.camera.status == .off && fixture.hardware.runningCount == 0)
        // Should the message about unlocking ever get lost, the shortcut still works.
        fixture.session.post(name: .init("com.apple.screenIsLocked"), object: nil)
        await fixture.show()
    }

    @Test func systemPortraitIsReported() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.settings.backgroundMode = .blur
        await fixture.show()
        fixture.hardware.current?.send(.systemPortraitChanged(isActive: true))
        #expect(await eventually { fixture.camera.isSystemPortraitActive })
        fixture.camera.turnOff()
        #expect(await eventually { !fixture.camera.isSystemPortraitActive })
    }

    // MARK: Permission

    @Test func explainsThenAsksThenShowsTheBubble() async throws {
        let fixture = try CameraFixture(permission: .notDetermined)
        defer { fixture.finish() }
        fixture.services.state.setAnnotationMode(.draw)
        fixture.camera.turnOn()
        let window = try #require(fixture.camera.access.window)
        #expect(fixture.permissions.requests.isEmpty, "the explanation comes first")
        #expect(!fixture.services.recordedWindows.windowIDs.contains(CGWindowID(window.windowNumber)))
        #expect(fixture.services.state.annotationMode == .pointer, "drawing would catch the clicks")
        #expect(!fixture.camera.isOn && fixture.hardware.runningCount == 0)
        await fixture.camera.access.ask()
        #expect(window.level < .drawingOverlay, "the system's question must not end up below it")
        #expect(fixture.permissions.requests == [.camera] && fixture.camera.access.window == nil)
        #expect(await eventually { fixture.bubble.isShown })
    }

    @Test func afterARefusalSwitchingItOnInSystemSettingsIsEnough() async throws {
        let fixture = try CameraFixture(permission: .notDetermined)
        defer { fixture.finish() }
        fixture.permissions.answer = .denied
        fixture.camera.turnOn()
        await fixture.camera.access.ask()
        #expect(fixture.camera.access.window != nil && !fixture.camera.isOn)
        fixture.permissions.camera = .granted
        #expect(await eventually { fixture.bubble.isShown && fixture.camera.access.window == nil })
    }

    @Test func permissionThatWasTakenAwayIsExplained() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.hardware.state.withLock { $0.error = .notAuthorized }
        fixture.camera.turnOn()
        fixture.permissions.camera = .denied
        #expect(await eventually { fixture.camera.access.window != nil })
        #expect(!fixture.camera.isOn && !fixture.bubble.isShown && fixture.camera.status == .off)
        fixture.camera.access.close()
        #expect(fixture.camera.access.window == nil)
    }

    @Test func aPreviewNeverOpensACameraWithoutPermission() async throws {
        let fixture = try CameraFixture(permission: .denied)
        defer { fixture.finish() }
        let preview = NSObject()
        fixture.camera.addPreview(preview)
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.hardware.runningCount == 0 && fixture.permissions.requests.isEmpty)
        fixture.permissions.camera = .granted
        fixture.services.permissions.refresh()
        #expect(await eventually { fixture.camera.status == .running })
        fixture.camera.removePreview(preview)
        #expect(await eventually { fixture.camera.status == .off })
    }

    // MARK: Preview and settings

    @Test func thePreviewAloneRunsTheCameraWithoutABubble() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let preview = NSObject()
        fixture.camera.addPreview(preview)
        #expect(await eventually { fixture.camera.status == .running })
        #expect(!fixture.bubble.isShown && !fixture.camera.isOn)
        fixture.camera.turnOn()
        #expect(await eventually { fixture.bubble.isShown })
        fixture.camera.removePreview(preview)
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.camera.status == .running, "the bubble still needs it")
    }

    @Test func thePreviewDoesNotKeepTheLastPictureWithoutACamera() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let preview = LivePictureView(camera: fixture.camera)
        preview.frame = CGRect(x: 0, y: 0, width: 160, height: 90)
        preview.layoutSubtreeIfNeeded()
        let middle = CGPoint(x: preview.picture.bounds.midX, y: preview.picture.bounds.midY)
        let source = SyntheticFrameSource(content: .emptyRoom, width: 160, height: 90)
        let frame = try #require(source.makeFrame(index: 0, time: .zero))
        for status in [CameraCoordinator.Status.disconnected, .failed, .noCamera] {
            preview.picture.display(frame)
            preview.statusChanged(to: .running)
            #expect(preview.picture.isVisible(at: middle))
            preview.statusChanged(to: status)
            #expect(!preview.picture.isVisible(at: middle))
        }
    }

    @Test func effectsFollowTheSettings() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let (settings, pipeline) = (fixture.settings, fixture.camera.pipeline)
        #expect(pipeline.effect == .none && !pipeline.isMirrored)
        settings.backgroundMode = .blur
        settings.blurStrength = 0.8
        settings.mirrorsCamera = true
        #expect(await eventually { pipeline.effect == .blur(strength: 0.8) && pipeline.isMirrored })
        settings.backgroundMode = .replace
        settings.backgroundReplacement = .color(SettingsColor(red: 1, green: 0, blue: 0))
        #expect(await eventually { pipeline.effect == .replace(.color(red: 1, green: 0, blue: 0)) })
        settings.backgroundReplacement = .builtIn("bookshelf")
        #expect(await eventually { pipeline.effect == .replace(.builtIn(.bookshelf)) })
        settings.backgroundMode = .remove
        #expect(await eventually { pipeline.effect == .remove })
        #expect(pipeline.outline == nil)
        settings.outlineChoice = .glow
        settings.cameraOutlineColor = SettingsColor(red: 0, green: 1, blue: 0)
        #expect(await eventually { pipeline.outline == PersonOutline(style: .glow, red: 0, green: 1, blue: 0) })
        settings.outlineChoice = nil
        #expect(await eventually { pipeline.outline == nil })
    }

    @Test func theOwnPictureIsCopiedAndAMissingOneNeverShowsTheRoom() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let original = fixture.folder.appending(path: "holiday.png")
        let image = try #require(BuiltInBackground.sunnyWall.makeImage(width: 3000, height: 1500))
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: original)
        await fixture.camera.useOwnPicture(original)
        try FileManager.default.removeItem(at: original)
        #expect(await eventually { fixture.camera.ownPicture != nil })
        let picture = try #require(fixture.camera.ownPicture)
        #expect(picture.cgImage.width == 1920)
        #expect(await eventually { fixture.camera.pipeline.effect == .replace(.image(picture)) })

        // It stays available next to the other backgrounds.
        fixture.settings.backgroundReplacement = .builtIn("chalkboard")
        #expect(await eventually { fixture.camera.pipeline.effect == .replace(.builtIn(.chalkboard)) })
        fixture.camera.reuseOwnPicture()
        #expect(await eventually { fixture.camera.pipeline.effect == .replace(.image(picture)) })

        fixture.settings.backgroundReplacement = .image(fixture.folder.appending(path: "gone.jpg"))
        #expect(await eventually { fixture.camera.isOwnPictureMissing })
        #expect(await eventually { fixture.camera.pipeline.effect == .replace(.builtIn(.calmGradient)) })
    }
}

/// Work in progress can keep the camera alive longer than the services, at the end of a test or when quitting.
@MainActor
@Suite struct CameraWithoutServicesTests {
    private let sandbox: Sandbox
    private let hardware = FakeHardware()
    private let permissions: FakePermissions
    private let settings: SettingsStore
    private let camera: CameraCoordinator
    private var services: AppServices?
    private weak var freed: AppServices?

    init() throws {
        sandbox = try Sandbox()
        permissions = FakePermissions(camera: .granted)
        let services = AppServices(configuration: sandbox.configuration, permissionProvider: permissions)
        settings = services.settings
        camera = CameraCoordinator(
            services: services,
            system: hardware.system(needsPermission: true),
            displays: { [CameraFixture.laptop] },
            sleepWatcher: SleepWatcher(workspace: NotificationCenter(), session: NotificationCenter()) { false },
            orderFront: { _ in }
        )
        camera.start()
        self.services = services
        freed = services
    }

    @Test(arguments: [true, false])
    mutating func whileTheCameraStarts(isStopped: Bool) async throws {
        // Makes starting take a while.
        hardware.state.withLock { $0.earlyEvent = .systemPortraitChanged(isActive: false) }
        camera.turnOn()
        #expect(await eventually { hardware.runningCount == 1 })
        #expect(camera.status == .starting)
        if isStopped { camera.stop() }
        services = nil
        #expect(freed == nil)
        settings.cameraID = "usb"
        settings.backgroundMode = .remove
        if !isStopped {
            #expect(await eventually { hardware.current?.id == "usb" && camera.status == .running })
            #expect(await eventually { camera.pipeline.effect == .remove })
            hardware.current?.send(.failed)
            #expect(await eventually { camera.status == .failed })
            camera.stop()
        }
        #expect(await eventually { hardware.runningCount == 0 })
    }

    @Test mutating func whileAPictureIsCopied() async throws {
        let original = sandbox.folder.appending(path: "holiday.png")
        let image = try #require(BuiltInBackground.sunnyWall.makeImage(width: 3000, height: 1500))
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: original)
        let copying = Task { [camera] in await camera.useOwnPicture(original) }
        await Task.yield()
        camera.stop()
        services = nil
        #expect(freed == nil)
        await copying.value
        #expect(settings.backgroundMode == .replace)
    }

    @Test mutating func whileAskingForPermission() async throws {
        permissions.camera = .notDetermined
        camera.turnOn()
        #expect(camera.access.window != nil)
        services = nil
        #expect(freed == nil)
        await camera.access.ask()
        #expect(camera.access.window == nil)
        #expect(await eventually { camera.status == .running })
        camera.stop()
        #expect(await eventually { hardware.runningCount == 0 })
    }
}

@MainActor
@Suite struct BubbleWindowTests {
    @Test func aDraggedBubbleSnapsAndComesBackWhereItWas() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        #expect(fixture.bubble.panel.frame == CGRect(x: 1440 - 24 - 220, y: 24, width: 220, height: 220))
        await fixture.drag(by: CGSize(width: -1150, height: 30))
        #expect(fixture.bubble.panel.frame.origin == CGPoint(x: 24, y: 24), "close to the corner")
        #expect(fixture.settings.bubblePlacements.first?.corner == "bottomLeft")
        await fixture.drag(by: CGSize(width: 500, height: 300))
        let place = fixture.bubble.panel.frame
        #expect(place.origin == CGPoint(x: 524, y: 324))

        fixture.camera.turnOff()
        #expect(await eventually { fixture.camera.status == .off })
        await fixture.show()
        #expect(
            abs(fixture.bubble.panel.frame.minX - place.minX) < 0.01 && fixture.bubble.panel.frame.size == place.size
        )
    }

    @Test func theEdgeResizesAndASizeFromTheSettingsWinsAgain() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        let start = fixture.bubble.panel.frame
        await fixture.grab(CGPoint(x: start.minX + 2, y: start.midY), by: CGSize(width: -40, height: 0))
        #expect(fixture.bubble.panel.frame.height == 260 && fixture.bubble.panel.frame.maxX == start.maxX)
        #expect(fixture.settings.bubbleCustomHeight == 260 && fixture.settings.sizeChoice == nil)
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.bubble.panel.frame.height == 140 })
        fixture.settings.shapeChoice = .roundedRect
        #expect(await eventually { fixture.bubble.picture.shape == .roundedRect })
        #expect(fixture.bubble.panel.frame.width > 200)
    }

    /// Without a camera, because the effects of several running at once can crash Vision.
    @Test func withoutABackgroundTheBubbleCanLeaveTheScreen() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let settings = fixture.settings
        func makeBubble() -> BubbleWindowController {
            BubbleWindowController(
                settings: settings,
                recordedWindows: fixture.services.recordedWindows,
                displays: { [CameraFixture.laptop] },
                orderFront: { _ in },
                notifications: fixture.screens
            )
        }
        settings.shapeChoice = .roundedRect
        settings.sizeChoice = .large
        settings.backgroundMode = .remove
        let bubble = makeBubble()
        bubble.show(fixture.camera.pipeline)
        let source = SyntheticFrameSource(content: .emptyRoom, width: 160, height: 90)
        bubble.picture.display(try #require(source.makeFrame(index: 0, time: .zero)))

        let start = bubble.panel.frame
        let middle = CGPoint(x: start.midX, y: start.midY)
        bubble.pointerDown(at: middle)
        // Down to the right, until only the upper left quarter is on the screen.
        let corner = CGPoint(x: 1440, y: 0)
        bubble.pointerUp(at: corner)
        let outside = CGRect(origin: CGPoint(x: 1440 - start.width / 2, y: -160), size: start.size)
        func isOutside(_ bubble: BubbleWindowController) -> Bool {
            let frame = bubble.panel.frame
            return abs(frame.minX - outside.minX) <= 1 && abs(frame.minY - outside.minY) <= 1
        }
        #expect(isOutside(bubble))

        settings.backgroundMode = .blur
        #expect(
            await eventually { CameraFixture.laptop.screen.visibleFrame.contains(bubble.panel.frame) },
            "a whole picture stays on the screen"
        )
        settings.backgroundMode = .remove
        #expect(await eventually { isOutside(bubble) })
        bubble.hide()

        let next = makeBubble()
        next.show(fixture.camera.pipeline)
        #expect(isOutside(next), "also after a restart")
        // Recording the display must not move it.
        let screen = CameraFixture.laptop.screen
        let area = RecordedArea(
            displayUUID: "laptop",
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            isWholeDisplay: true
        )
        #expect(next.stay(in: area) && isOutside(next))
        next.move(to: .topLeft)
        #expect(screen.visibleFrame.contains(next.panel.frame))
        next.hide()
    }

    /// Settings are followed one turn later. The Dock or a display may change, or the bubble come back, before that.
    @Test func aSizeChosenRightBeforeTheDisplaysChangeIsNotLost() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.bubble.move(to: .topLeft)
        fixture.settings.sizeChoice = .small
        fixture.settings.shapeChoice = .roundedRect
        fixture.changeDisplays()
        #expect(fixture.settings.sizeChoice == .small)
        #expect(fixture.bubble.panel.frame.height == 140 && fixture.bubble.picture.shape == .roundedRect)

        fixture.bubble.hide()
        fixture.settings.sizeChoice = .large
        fixture.bubble.show(fixture.camera.pipeline)
        #expect(fixture.settings.sizeChoice == .large && fixture.bubble.panel.frame.height == 320)
        fixture.settings.sizeChoice = .extraLarge
        // Two thirds of this display; a larger one shows all 640 points.
        #expect(await eventually { fixture.bubble.panel.frame.height == 600 })
    }

    @Test func theBubbleStaysInTheRecordedAreaAndGoesBack() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.displays = [CameraFixture.laptop, CameraFixture.projector]
        await fixture.show()
        fixture.bubble.move(to: .topLeft)
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.bubble.panel.frame.height == 140 })
        let home = fixture.bubble.panel.frame
        var area = RecordedArea(
            displayUUID: "projector",
            frame: CGRect(x: -1800, y: 200, width: 800, height: 600),
            visibleFrame: CGRect(x: -1800, y: 200, width: 800, height: 600),
            isWholeDisplay: false
        )
        #expect(fixture.bubble.stay(in: area))
        #expect(area.frame.contains(fixture.bubble.panel.frame) && fixture.bubble.panel.frame.height == 140)
        // It can be moved within the area, and follows a window that moves.
        await fixture.drag(by: CGSize(width: 3000, height: 0))
        #expect(area.frame.contains(fixture.bubble.panel.frame))
        area.frame.origin.y += 100
        area.visibleFrame = area.frame
        #expect(fixture.bubble.stay(in: area))
        #expect(area.frame.contains(fixture.bubble.panel.frame))
        #expect(fixture.settings.bubblePlacements.map(\.displayUUID) == ["laptop"], "only for this recording")
        #expect(fixture.bubble.stay(in: nil))
        #expect(fixture.bubble.panel.frame == home)
        area.frame.size = CGSize(width: 150, height: 100)
        area.visibleFrame = area.frame
        #expect(!fixture.bubble.stay(in: area))
        #expect(fixture.bubble.panel.frame == home)
    }

    @Test func everyDisplayRemembersItsOwnSizeAndPlace() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.bubble.move(to: .topRight)
        fixture.displays.append(CameraFixture.projector)
        fixture.settings.sizeChoice = .large
        #expect(await eventually { fixture.bubble.panel.frame.height == 320 })
        await fixture.drag(by: CGSize(width: -1600, height: -200))
        let onProjector = fixture.bubble.panel.frame
        #expect(onProjector.maxX < 0)
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.bubble.panel.frame.height == 140 })

        fixture.displays = [CameraFixture.laptop]
        fixture.changeDisplays()
        #expect(fixture.bubble.panel.frame == CGRect(x: 1440 - 24 - 320, y: 870 - 24 - 320, width: 320, height: 320))
        #expect(fixture.settings.sizeChoice == .large)

        fixture.displays = [CameraFixture.laptop, CameraFixture.projector]
        fixture.changeDisplays()
        #expect(fixture.bubble.panel.frame.maxX < 0 && fixture.bubble.panel.frame.height == 140)
    }

    @Test func aSizeChosenWhileHiddenIsUsed() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.bubble.move(to: .topLeft)
        fixture.camera.turnOff()
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.settings.bubblePlacements.first?.size == "small" })
        await fixture.show()
        #expect(fixture.bubble.panel.frame.height == 140)
    }

    @Test func theMouseOnlyReachesThePicture() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        let (bubble, panel) = (fixture.bubble, fixture.bubble.panel)
        #expect(await eventually { bubble.picture.isVisible(at: CGPoint(x: 110, y: 110)) })
        bubble.pointerMoved(to: CGPoint(x: panel.frame.midX, y: panel.frame.midY))
        #expect(!panel.ignoresMouseEvents)
        bubble.pointerMoved(to: CGPoint(x: panel.frame.minX + 5, y: panel.frame.minY + 5))
        #expect(panel.ignoresMouseEvents)
        // A click there does not pick the bubble up either.
        let frame = panel.frame
        bubble.pointerDown(at: CGPoint(x: frame.minX + 5, y: frame.minY + 5))
        bubble.pointerUp(at: CGPoint(x: frame.minX - 200, y: frame.minY + 200))
        #expect(panel.frame == frame)
    }

    @Test func aPenStrokeAcrossTheEdgeShowsNoOutline() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        await fixture.show()
        let bubble = fixture.bubble
        let edge = CGPoint(x: bubble.panel.frame.minX + 3, y: bubble.panel.frame.midY)
        #expect(await eventually { bubble.picture.isVisible(at: CGPoint(x: 110, y: 110)) })
        bubble.pointerMoved(to: edge, isPressed: false)
        #expect(bubble.showsOutline)
        bubble.pointerMoved(to: edge, isPressed: true)
        #expect(!bubble.showsOutline)

        bubble.pointerMoved(to: .zero, isPressed: false)
        bubble.pointerMoved(to: edge, isPressed: true)
        #expect(!bubble.showsOutline && bubble.panel.ignoresMouseEvents, "the stroke goes on below the bubble")
    }
}
