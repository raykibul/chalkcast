import AppKit

/// A window to draw on: the transparent overlay of a display, or the whiteboard.
///
/// It becomes key without activating Chalkcast, so the app being explained stays in front.
final class CanvasPanel: NSPanel {
    /// Set to false to leave the keyboard to other apps.
    var acceptsKey = true
    /// Called before a click on the window is handled.
    var onMouseDown: (() -> Void)?

    /// Covers a whole display, including the menu bar.
    init(covering frame: CGRect, level: NSWindow.Level) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        configure()
    }

    /// An ordinary window with a title bar.
    init(title: String, frame: CGRect) {
        super.init(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.title = title
        setFrame(frame, display: false)
        contentMinSize = NSSize(width: 360, height: 240)
        titlebarAppearsTransparent = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        configure()
    }

    private func configure() {
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }

    /// AppKit would otherwise push the window out from under the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        styleMask.contains(.titled) ? super.constrainFrameRect(frameRect, to: screen) : frameRect
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { onMouseDown?() }
        super.sendEvent(event)
    }

    /// A menu bar app has no File menu that would provide ⌘W.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if styleMask.contains(.closable), modifiers == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
