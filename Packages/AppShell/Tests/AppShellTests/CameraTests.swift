import AppKit
import CameraKit
import CoreMedia
import Foundation
import PlatformKit
import Synchronization
import Testing

@testable import AppShell

/// A camera that is unplugged and plugged back in by the test.
private final class FakeCamera: CameraFrameSource {
    typealias EventHandler = @Sendable (CameraSourceEvent) -> Void

    let id: String?
    let error: CameraSourceError?
    private let handler = Mutex<EventHandler?>(nil)
    private let pictures = SyntheticFrameSource(content: .emptyRoom, width: 160, height: 90)

    init(id: String?, error: CameraSourceError?) {
        self.id = id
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
    }

    func stop() {
        pictures.stop()
        handler.withLock { $0 = nil }
    }
    func send(_ event: CameraSourceEvent) { handler.withLock { $0 }?(event) }
}

/// The cameras of a Mac that does not exist.
private final class FakeHardware: Sendable {
    struct State {
        var cameras = [
            CameraDevice(id: "built-in", name: "Built-in", kind: .builtIn),
            CameraDevice(id: "usb", name: "USB", kind: .external),
        ]
        var error: CameraSourceError?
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
            makeSource: { [self] id in
                state.withLock {
                    let camera = FakeCamera(id: id, error: $0.error)
                    $0.opened.append(camera)
                    return camera
                }
            }
        )
    }
}

@MainActor
private final class FakePermissions: PermissionProvider {
    var camera: SystemAuthorization
    var answer: SystemAuthorization = .granted
    private(set) var requests: [Permission] = []
    private(set) var openedSettings: [Permission] = []

    init(camera: SystemAuthorization) { self.camera = camera }

    func authorization(for permission: Permission) -> SystemAuthorization {
        permission == .camera ? camera : .notDetermined
    }
    func requestAccess(to permission: Permission) async {
        requests.append(permission)
        if camera == .notDetermined { camera = answer }
    }
    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }
}

/// The camera feature in a sandbox, with fake cameras and displays, and windows that stay off the screen.
@MainActor
private final class Fixture {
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

    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let hardware = FakeHardware()
    let permissions: FakePermissions
    let services: AppServices
    var displays = [laptop]
    private(set) lazy var camera = CameraCoordinator(
        services: services,
        system: hardware.system(needsPermission: true),
        displays: { [unowned self] in displays },
        orderFront: { _ in }
    )

    var settings: SettingsStore { services.settings }
    var bubble: BubbleWindowController { camera.bubble }

    init(permission: SystemAuthorization = .granted) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        permissions = FakePermissions(camera: permission)
        services = AppServices(
            configuration: try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path]),
            permissionProvider: permissions
        )
        camera.start()
    }

    func finish() {
        camera.stop()
        services.configuration.defaults.removePersistentDomain(forName: folder.appending(path: "settings").path)
        try? FileManager.default.removeItem(at: folder)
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
private func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@MainActor
@Suite struct CameraCoordinatorTests {
    @Test func theShortcutTurnsTheCameraOnAndReallyOff() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        #expect(fixture.hardware.runningCount == 0)
        fixture.services.hotkeys.trigger(.toggleCamera)
        #expect(await eventually { fixture.bubble.isShown })
        #expect(fixture.hardware.runningCount == 1)
        #expect(!fixture.services.captureExclusions.windowIDs.contains(CGWindowID(fixture.bubble.panel.windowNumber)))

        fixture.services.hotkeys.trigger(.toggleCamera)
        #expect(!fixture.bubble.isShown)
        #expect(await eventually { fixture.hardware.runningCount == 0 && fixture.camera.status == .off })
    }

    @Test func quickTogglingEndsInTheLastState() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture()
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
        let fixture = try Fixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.hardware.current?.send(.failed)
        #expect(await eventually { !fixture.camera.isOn && !fixture.bubble.isShown })
        #expect(await eventually { fixture.hardware.runningCount == 0 })
        await fixture.show()
        #expect(fixture.hardware.runningCount == 1)
    }

    @Test func startsWithTheFirstCameraThatAppears() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture()
        defer { fixture.finish() }
        fixture.settings.cameraID = "left at school"
        await fixture.show()
        #expect(fixture.hardware.current?.id == nil)
        fixture.settings.cameraID = "usb"
        #expect(await eventually { fixture.hardware.current?.id == "usb" && fixture.camera.status == .running })
        #expect(fixture.hardware.runningCount == 1 && fixture.bubble.isShown)
    }

    @Test func systemPortraitIsReported() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture(permission: .notDetermined)
        defer { fixture.finish() }
        fixture.services.state.setAnnotationMode(.draw)
        fixture.camera.turnOn()
        let window = try #require(fixture.camera.access.window)
        #expect(fixture.permissions.requests.isEmpty, "the explanation comes first")
        #expect(fixture.services.captureExclusions.windowIDs.contains(CGWindowID(window.windowNumber)))
        #expect(fixture.services.state.annotationMode == .pointer, "drawing would catch the clicks")
        #expect(!fixture.camera.isOn && fixture.hardware.runningCount == 0)
        await fixture.camera.access.ask()
        #expect(fixture.permissions.requests == [.camera] && fixture.camera.access.window == nil)
        #expect(await eventually { fixture.bubble.isShown })
    }

    @Test func afterARefusalSwitchingItOnInSystemSettingsIsEnough() async throws {
        let fixture = try Fixture(permission: .notDetermined)
        defer { fixture.finish() }
        fixture.permissions.answer = .denied
        fixture.camera.turnOn()
        await fixture.camera.access.ask()
        #expect(fixture.camera.access.window != nil && !fixture.camera.isOn)
        fixture.permissions.camera = .granted
        #expect(await eventually { fixture.bubble.isShown && fixture.camera.access.window == nil })
    }

    @Test func permissionThatWasTakenAwayIsExplained() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture(permission: .denied)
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
        let fixture = try Fixture()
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

    @Test func effectsFollowTheSettings() async throws {
        let fixture = try Fixture()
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
    }

    @Test func theOwnPictureIsCopiedAndAMissingOneNeverShowsTheRoom() async throws {
        let fixture = try Fixture()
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

@MainActor
@Suite struct BubbleWindowTests {
    @Test func aDraggedBubbleSnapsAndComesBackWhereItWas() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture()
        defer { fixture.finish() }
        await fixture.show()
        let start = fixture.bubble.panel.frame
        await fixture.grab(CGPoint(x: start.minX + 2, y: start.midY), by: CGSize(width: -40, height: 0))
        #expect(fixture.bubble.panel.frame.height == 260 && fixture.bubble.panel.frame.maxX == start.maxX)
        #expect(fixture.settings.bubbleCustomHeight == 260 && fixture.settings.sizeChoice == nil)
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.bubble.panel.frame.height == 140 })
        fixture.settings.shapeChoice = .roundedRect
        #expect(await eventually { fixture.bubble.panel.frame.width > 200 })
        #expect(fixture.bubble.picture.shape == .roundedRect)
    }

    @Test func everyDisplayRemembersItsOwnSizeAndPlace() async throws {
        let fixture = try Fixture()
        defer { fixture.finish() }
        await fixture.show()
        fixture.bubble.move(to: .topRight)
        fixture.displays.append(Fixture.projector)
        fixture.settings.sizeChoice = .large
        #expect(await eventually { fixture.bubble.panel.frame.height == 320 })
        await fixture.drag(by: CGSize(width: -1600, height: -200))
        let onProjector = fixture.bubble.panel.frame
        #expect(onProjector.maxX < 0)
        fixture.settings.sizeChoice = .small
        #expect(await eventually { fixture.bubble.panel.frame.height == 140 })

        fixture.displays = [Fixture.laptop]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(fixture.bubble.panel.frame == CGRect(x: 1440 - 24 - 320, y: 870 - 24 - 320, width: 320, height: 320))
        #expect(fixture.settings.sizeChoice == .large)

        fixture.displays = [Fixture.laptop, Fixture.projector]
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(fixture.bubble.panel.frame.maxX < 0 && fixture.bubble.panel.frame.height == 140)
    }

    @Test func aSizeChosenWhileHiddenIsUsed() async throws {
        let fixture = try Fixture()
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
        let fixture = try Fixture()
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
}

@MainActor
@Suite struct CameraMenuTests {
    @Test func theMenuShowsTheGlobalShortcut() throws {
        let shortcut = try #require(HotkeyManager.inMemory().menuShortcut(for: .toggleCamera))
        #expect(shortcut.key == "c" && shortcut.modifiers == [.option, .command])
    }
}
