import AppKit
import PlatformKit
import SwiftUI

/// Explains why Chalkcast needs the camera before macOS asks, and shows the way to System Settings after a refusal.
@MainActor
final class CameraAccessWindow {
    /// Can be gone while macOS still asks for permission.
    private weak var services: AppServices?
    private let permissions: PermissionsManager
    private let captureExclusions: CaptureExclusions
    private let orderFront: @MainActor (NSWindow) -> Void
    private let onGranted: @MainActor () -> Void
    private(set) var window: NSWindow?
    private var watching: Task<Void, Never>?
    private var closeObserver: (any NSObjectProtocol)?

    init(
        services: AppServices?,
        permissions: PermissionsManager,
        captureExclusions: CaptureExclusions,
        orderFront: @escaping @MainActor (NSWindow) -> Void,
        onGranted: @escaping @MainActor () -> Void
    ) {
        self.services = services
        self.permissions = permissions
        self.captureExclusions = captureExclusions
        self.orderFront = orderFront
        self.onGranted = onGranted
    }

    func show() {
        if window == nil {
            let window = NSPanel(
                contentRect: .init(x: 0, y: 0, width: 380, height: 300),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Camera Access"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isMovableByWindowBackground = true
            window.contentView = NSHostingView(
                rootView: CameraAccessContent(
                    permissions: permissions,
                    openSettings: { [weak self] in self?.openSettings() },
                    ask: { [weak self] in Task { await self?.ask() } },
                    cancel: { [weak self] in self?.close() }
                )
            )
            window.center()
            captureExclusions.add(window)
            self.window = window
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.forget() }
            }
        }
        if let window {
            // Above a full-screen whiteboard, which stays open when drawing stops.
            window.level = .controlBarPopup
            orderFront(window)
            if window.isVisible {
                NSApp.activate()
                window.makeKey()
            }
        }
        watch()
    }

    func close() { window?.close() }

    /// The window is closing, by its button or by ours.
    private func forget() {
        watching?.cancel()
        watching = nil
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        if let window { captureExclusions.remove(window) }
        window = nil
    }

    /// What "Continue" does.
    func ask() async {
        makeWayForSystem()
        if await permissions.request(.camera) == .granted { finish() }
    }

    /// What "Open System Settings" does.
    func openSettings() {
        makeWayForSystem()
        permissions.openSystemSettings(for: .camera)
    }

    /// The system's question and System Settings open below our floating windows.
    private func makeWayForSystem() {
        window?.level = .floating
        if let services, services.annotation.whiteboard.isFullScreen { services.annotation.setMode(.idle) }
    }

    /// macOS does not say when the teacher flips the switch in System Settings.
    private func watch() {
        watching?.cancel()
        watching = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                permissions.refresh()
                if permissions.status(for: .camera) == .granted { return finish() }
            }
        }
    }

    private func finish() {
        guard window != nil else { return }
        close()
        onGranted()
    }
}

/// Switches from the explanation to the way out when the teacher refuses.
private struct CameraAccessContent: View {
    let permissions: PermissionsManager
    let openSettings: () -> Void
    let ask: () -> Void
    let cancel: () -> Void

    var body: some View {
        CameraAccessView(
            status: permissions.status(for: .camera),
            openSettings: openSettings,
            ask: ask,
            cancel: cancel
        )
    }
}

struct CameraAccessView: View {
    let status: PermissionStatus
    let openSettings: () -> Void
    let ask: () -> Void
    let cancel: () -> Void

    private var isRefused: Bool { status == .denied }

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: isRefused ? "video.slash.fill" : "person.crop.circle.fill")
                .font(.system(size: 52))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isRefused ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(height: 60)
                .accessibilityHidden(true)
            Text(isRefused ? "Chalkcast can’t use the camera" : "Show yourself in your lessons")
                .font(.title3.bold())
            Text(
                isRefused
                    ? "To show the camera bubble, switch Chalkcast on in System Settings, under Privacy & Security > Camera. The bubble then appears by itself."
                    : "Your camera appears in a small bubble on the screen and in your recordings. The picture stays on this Mac. macOS asks for your permission next."
            )
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Now", action: cancel).keyboardShortcut(.cancelAction)
                if isRefused {
                    Button("Open System Settings", action: openSettings)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue", action: ask).keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.top, 8)
        }
        .padding(24)
        .frame(width: 380)
    }
}
