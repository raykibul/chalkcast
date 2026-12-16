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
    /// Called when a later feature refused after `prepareToQuit` returned true, so the app keeps running.
    func quitWasRefused()
    /// Called when the app quits. Must not block.
    func stop()
    /// With `--self-test`: uses the feature in the running app and reports what it finds. Features run one after another,
    /// after all have started. Close every window you open.
    func selfTest(_ test: SelfTest) async throws
}

extension FeatureCoordinator {
    func prepareToQuit() async -> Bool { true }
    func quitWasRefused() {}
    func selfTest(_ test: SelfTest) async throws {}
}

/// Everything shared between features, created once at launch. Coordinators reach each other only through here.
@MainActor
final class AppServices {
    let configuration: LaunchConfiguration
    let state = AppState()
    let settings: SettingsStore
    let permissions: PermissionsManager
    let hotkeys: HotkeyManager
    let recordedWindows = RecordedWindows()
    let questions = OpenQuestions()

    private(set) lazy var annotation = AnnotationCoordinator(services: self)
    private(set) lazy var recording = RecordingCoordinator(services: self)
    private(set) lazy var camera = CameraCoordinator(services: self)
    private(set) lazy var library = LibraryCoordinator(services: self)
    private(set) lazy var updates = UpdateCoordinator(
        services: self,
        isSandboxed: configuration.sandboxFolder != nil,
        makeUpdater: ChalkcastApp.makeUpdater
    )
    private(set) lazy var controlBar = ControlBarController(services: self)
    private(set) lazy var onboarding = OnboardingController(services: self)

    private lazy var selfTestRunner = configuration.selfTestFolder.map { SelfTestRunner(services: self, folder: $0) }
    private(set) lazy var quitController = QuitController { [weak self] in
        self?.recording.mayQuit() ?? true
    } prepare: { [weak self] in
        await self?.prepareToQuit() ?? true
    } remind: { [weak self] in
        self?.questions.bringForward()
    }

    var features: [any FeatureCoordinator] {
        [annotation, recording, camera, library, updates, controlBar, onboarding]
            + (selfTestRunner.map { [$0] } ?? [])
    }

    /// Tests pass a sandboxed configuration and a fake provider, and keep the instance alive while they use it. Without
    /// a provider, a sandbox gets its own: it must neither ask the user for anything nor depend on the Mac's settings.
    init(
        configuration: LaunchConfiguration = .fromCommandLine(),
        permissionProvider: (any PermissionProvider)? = nil
    ) {
        self.configuration = configuration
        let permissionProvider =
            permissionProvider
            ?? (configuration.sandboxFolder == nil
                ? SystemPermissionProvider() : SandboxPermissionProvider(usesRealScreen: configuration.usesRealScreen))
        settings = SettingsStore(defaults: configuration.defaults)
        permissions = PermissionsManager(provider: permissionProvider, defaults: configuration.defaults)
        hotkeys = configuration.sandboxFolder == nil ? HotkeyManager() : .inMemory()
    }

    func start() {
        for feature in features { feature.start() }
    }

    /// Always quit with this, never with `NSApp.terminate`; see `QuitController`.
    /// With `reopening`, the app opens again afterwards.
    func quit(reopening: Bool = false) { quitController.quit(reopening: reopening) }

    /// Asks every feature in turn; the first refusal ends it.
    func prepareToQuit() async -> Bool { await prepareToQuit(features) }

    func prepareToQuit(_ features: [any FeatureCoordinator]) async -> Bool {
        var prepared: [any FeatureCoordinator] = []
        for feature in features {
            guard await feature.prepareToQuit() else {
                for feature in prepared { feature.quitWasRefused() }
                return false
            }
            prepared.append(feature)
        }
        return true
    }

    func stop() {
        for feature in features { feature.stop() }
    }
}
