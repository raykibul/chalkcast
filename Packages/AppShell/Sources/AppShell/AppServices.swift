import AppKit
import PlatformKit

/// A feature wired into the app. Each coordinator owns its windows and services and lives in its own folder.
@MainActor
protocol FeatureCoordinator: AnyObject {
    /// Called once, after every coordinator exists. Set hotkey handlers here.
    func start()
    /// Called when the app quits. Must not block; see `AppDelegate` for work that has to finish first.
    func stop()
}

/// Everything shared between features, created once at launch. Coordinators reach each other only through here.
@MainActor
final class AppServices {
    let configuration: LaunchConfiguration
    let state = AppState()
    let settings: SettingsStore
    let permissions: PermissionsManager
    let hotkeys = HotkeyManager()
    let captureExclusions = CaptureExclusions()

    private(set) lazy var annotation = AnnotationCoordinator(services: self)
    private(set) lazy var recording = RecordingCoordinator(services: self)
    private(set) lazy var camera = CameraCoordinator(services: self)
    private(set) lazy var library = LibraryCoordinator(services: self)
    private(set) lazy var controlBar = ControlBarController(services: self)

    private var features: [any FeatureCoordinator] { [annotation, recording, camera, library, controlBar] }

    init(configuration: LaunchConfiguration = LaunchConfiguration()) {
        self.configuration = configuration
        settings = SettingsStore(defaults: configuration.defaults)
        permissions = PermissionsManager(defaults: configuration.defaults)
    }

    func start() {
        for feature in features { feature.start() }
    }

    func stop() {
        for feature in features { feature.stop() }
    }
}
