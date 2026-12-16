import AppKit
import SwiftUI

/// A normal window with SwiftUI content, for an app that usually has no Dock icon and no visible menu bar.
@MainActor
final class HostedWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    var didBecomeKey: () -> Void = {}
    /// Asked for every way of closing that the user has.
    var shouldClose: () -> Bool = { true }
    var didClose: () -> Void = {}

    private unowned let services: AppServices

    /// `frameName` remembers size and position between launches.
    init(_ content: some View, size: CGSize, minimumSize: CGSize, frameName: String, services: AppServices) {
        self.services = services
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars]
        window = ShortcutWindow(contentViewController: host)
        super.init()
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.contentMinSize = minimumSize
        window.setContentSize(size)
        window.center()
        // Frames are stored in the standard defaults, which a sandboxed run must not touch.
        if services.configuration.sandboxFolder == nil, !window.setFrameAutosaveName(frameName) {
            window.setFrameUsingName(frameName)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: .zero))
            window.setFrameOrigin(CGPoint(x: window.frame.minX + 24, y: window.frame.minY - 24))
        }
        window.delegate = self
    }

    func show() {
        services.annotation.uncoverWindows()
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Activation can be refused when another app is in use, for example after stopping with the global shortcut.
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        // Last, because an app without a visible window is not activated.
        NSApp.activate()
        services.captureExclusions.add(window)
    }

    func windowDidBecomeKey(_ notification: Notification) { didBecomeKey() }

    func windowShouldClose(_ sender: NSWindow) -> Bool { shouldClose() }

    func windowWillClose(_ notification: Notification) {
        services.captureExclusions.remove(window)
        didClose()
        // The view holds on to the owner of this window.
        Task { window.contentViewController = nil }
    }
}

/// The main menu of this app, which is not visible without a Dock icon, has the Edit commands but none for windows.
private final class ShortcutWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "w"): performClose(nil)
        case (.command, "m"): performMiniaturize(nil)
        default: return false
        }
        return true
    }
}
