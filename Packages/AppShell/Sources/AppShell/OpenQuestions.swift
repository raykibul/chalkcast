import AppKit

/// Windows with a question the user has not answered yet. Quitting waits for the answers, so they must be easy to find.
@MainActor
final class OpenQuestions {
    private var windows: [NSWindow] = []

    /// Brings the window to the front and remembers it until `end(_:)`.
    func begin(on window: NSWindow) {
        windows.append(window)
        bringForward()
    }

    func end(on window: NSWindow) {
        if let index = windows.lastIndex(where: { $0 === window }) { windows.remove(at: index) }
    }

    /// Shows the latest question again, for example when the user chooses Quit once more.
    func bringForward() {
        guard let window = windows.last else { return }
        window.bringToFront()
    }
}

extension NSWindow {
    /// Shows the window above those of other apps. Activation can be refused while another app is in use, for example
    /// after stopping with the global shortcut; the window is then visible but has no keyboard focus.
    func bringToFront() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        if isMiniaturized { deminiaturize(nil) }
        orderFrontRegardless()
        makeKeyAndOrderFront(nil)
        // Last, because an app without a visible window is not activated.
        NSApp.activate()
    }
}
