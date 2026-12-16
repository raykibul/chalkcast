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

    private let exclusions: CaptureExclusions

    /// `frameName` remembers size and position between launches.
    init(_ content: some View, size: CGSize, minimumSize: CGSize, frameName: String, services: AppServices) {
        exclusions = services.captureExclusions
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
        if window.isMiniaturized { window.deminiaturize(nil) }
        // Activation can be refused when another app is in use, for example after stopping with the global shortcut.
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        // Last, because an app without a visible window is not activated.
        NSApp.activate()
        exclusions.add(window)
    }

    func windowDidBecomeKey(_ notification: Notification) { didBecomeKey() }

    func windowShouldClose(_ sender: NSWindow) -> Bool { shouldClose() }

    func windowWillClose(_ notification: Notification) {
        exclusions.remove(window)
        didClose()
        // The view holds on to the owner of this window.
        Task { window.contentViewController = nil }
    }
}

/// Handles the everyday shortcuts itself if the main menu, which is not visible for this kind of app, lacks them.
private final class ShortcutWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return true }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let action: Selector? =
            switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
            case (.command, "w"): #selector(NSWindow.performClose(_:))
            case (.command, "m"): #selector(NSWindow.performMiniaturize(_:))
            case (.command, "x"): #selector(NSText.cut(_:))
            case (.command, "c"): #selector(NSText.copy(_:))
            case (.command, "v"): #selector(NSText.paste(_:))
            case (.command, "a"): #selector(NSText.selectAll(_:))
            case (.command, "z"): Selector(("undo:"))
            case ([.command, .shift], "z"): Selector(("redo:"))
            default: nil
            }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}
