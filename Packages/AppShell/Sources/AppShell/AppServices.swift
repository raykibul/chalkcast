import AppKit
import PlatformKit

/// A feature wired into the app. Each coordinator owns its windows and services and lives in its own folder.
@MainActor
protocol FeatureCoordinator: AnyObject {
    /// Called once, after every coordinator exists. Set hotkey handlers here.
    func start()
    /// Called before quitting, for work that has to finish first, such as saving a recording. Return false to
    /// keep the app running.
    func prepareToQuit() async -> Bool
    /// Called when the app quits. Must not block.
    func stop()
}

extension FeatureCoordinator {
    func prepareToQuit() async -> Bool { true }
}

/// Everything shared between features, created once at launch. Coordinators reach each other only through here.
@MainActor
final class AppServices {
    let configuration: LaunchConfiguration
    let state = AppState()
    let settings: SettingsStore
    let permissions: PermissionsManager
    let hotkeys: HotkeyManager
    let captureExclusions = CaptureExclusions()

    private(set) lazy var annotation = AnnotationCoordinator(services: self)
    private(set) lazy var recording = RecordingCoordinator(services: self)
    private(set) lazy var camera = CameraCoordinator(services: self)
    private(set) lazy var library = LibraryCoordinator(services: self)
    private(set) lazy var controlBar = ControlBarController(services: self)

    private var features: [any FeatureCoordinator] { [annotation, recording, camera, library, controlBar] }

    /// Tests pass a sandboxed configuration and a fake provider, and keep the instance alive while they use it.
    init(
        configuration: LaunchConfiguration = .fromCommandLine(),
        permissionProvider: any PermissionProvider = SystemPermissionProvider()
    ) {
        self.configuration = configuration
        settings = SettingsStore(defaults: configuration.defaults)
        permissions = PermissionsManager(provider: permissionProvider, defaults: configuration.defaults)
        hotkeys = configuration.sandboxFolder == nil ? HotkeyManager() : .inMemory()
    }

    func start() {
        for feature in features { feature.start() }
    }

    /// Asks every feature in turn; the first refusal ends it.
    func prepareToQuit() async -> Bool {
        for feature in features where !(await feature.prepareToQuit()) { return false }
        return true
    }

    func stop() {
        for feature in features { feature.stop() }
    }
}
