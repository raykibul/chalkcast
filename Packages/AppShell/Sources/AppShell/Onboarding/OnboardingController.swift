import AppKit
import Observation
import PlatformKit
import SwiftUI

/// First-launch window that explains the three permissions, and the place where Chalkcast asks for them (spec 9.1).
/// macOS is only ever asked when the teacher presses a button.
@MainActor
@Observable
final class OnboardingController: FeatureCoordinator {
    enum Step: Int, CaseIterable {
        case welcome, screenRecording, microphone, camera, ready

        var permission: Permission? {
            switch self {
            case .screenRecording: .screenRecording
            case .microphone: .microphone
            case .camera: .camera
            case .welcome, .ready: nil
            }
        }
    }

    var step = Step.welcome
    /// The teacher was sent to System Settings for screen recording, after which macOS may want a restart.
    private(set) var hasAskedForScreen = false

    @ObservationIgnored private(set) var window: NSWindow?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var closeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var reopensAfterQuitting = false
    /// Can be gone while macOS still asks for a permission.
    @ObservationIgnored private(set) weak var services: AppServices?
    @ObservationIgnored let permissions: PermissionsManager
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let isSelfTest: Bool
    @ObservationIgnored private let orderFront: @MainActor (NSWindow) -> Void

    init(services: AppServices, orderFront: @escaping @MainActor (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) })
    {
        self.services = services
        permissions = services.permissions
        settings = services.settings
        isSelfTest = services.configuration.selfTestFolder != nil
        self.orderFront = orderFront
    }

    func start() {
        // A self-test shows this window itself.
        guard !isSelfTest, !settings.hasCompletedOnboarding else { return }
        show()
    }

    func stop() {
        watching?.cancel()
        guard reopensAfterQuitting else { return }
        do { try Relauncher.schedule() } catch { log.error("Could not arrange to reopen the app") }
    }

    func selfTest(_ test: SelfTest) async throws { try await runSelfTest(test) }

    // MARK: Window

    func show() {
        guard let services else { return }
        services.annotation.uncoverWindows()
        permissions.refresh()
        if window == nil {
            step = firstStep
            hasAskedForScreen = permissions.status(for: .screenRecording) == .denied
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 540, height: 460),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Welcome to Chalkcast"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: OnboardingView(onboarding: self, services: services))
            // The title bar is invisible; the content may use its space.
            host.safeAreaRegions = []
            window.contentView = host
            window.setContentSize(CGSize(width: 540, height: 460))
            window.center()
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.closed() }
            }
            self.window = window
            watch()
        }
        if let window {
            orderFront(window)
            if window.isVisible { NSApp.activate() }
        }
    }

    /// After "Quit and Reopen" the window continues where it was.
    private var firstStep: Step {
        let hasStarted = Permission.allCases.contains { permissions.status(for: $0) != .notDetermined }
        guard hasStarted else { return .welcome }
        return Step.allCases.first { step in step.permission.map { permissions.status(for: $0) != .granted } ?? false }
            ?? .ready
    }

    /// Closing means "not now". The window does not come back by itself, because recording asks for what it needs.
    private func closed() {
        watching?.cancel()
        watching = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        window = nil
        if !reopensAfterQuitting { settings.hasCompletedOnboarding = true }
    }

    func finish() { window?.close() }

    func next() { step = Step(rawValue: step.rawValue + 1) ?? .ready }
    func back() { step = Step(rawValue: step.rawValue - 1) ?? .welcome }

    /// macOS does not say when the teacher flips a switch in System Settings.
    private func watch() {
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.permissions.refresh()
            }
        }
    }

    // MARK: Asking

    /// Brings up macOS's question or, once that was answered, System Settings. Call only when a button was pressed.
    func ask(for permission: Permission) async {
        permissions.refresh()
        let before = permissions.status(for: permission)
        if permission == .screenRecording { hasAskedForScreen = true }
        let after = await permissions.request(permission)
        // The question itself has a button for System Settings, so don't open them behind it.
        if after != .granted, before == .denied { permissions.openSystemSettings(for: permission) }
    }

    /// Saves a running recording, quits, and opens the app again.
    func quitAndReopen() {
        reopensAfterQuitting = true
        services?.quit()
    }
}
