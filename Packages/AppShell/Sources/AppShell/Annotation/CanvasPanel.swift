import AppKit

/// A window to draw on: the transparent overlay of a display, or the whiteboard.
///
/// It becomes key without activating Chalkcast, so the app being explained stays in front.
final class CanvasPanel: NSPanel {
    /// Set to false to leave the keyboard to other apps.
    var acceptsKey = true
    /// Called before a click on the window is handled.
    var onMouseDown: (() -> Void)?
    /// Asked first about ⌘Z (false) and ⇧⌘Z (true), except while typing. Returns whether it did something.
    var onUndo: ((_ isRedo: Bool) -> Bool)?
    /// Asked first about ⌘Q. Returns whether it did something; otherwise Chalkcast quits.
    var onQuit: (() -> Bool)?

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

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if key == "z", [.command, [.command, .shift]].contains(modifiers), !(firstResponder is NSText),
            onUndo?(modifiers.contains(.shift)) == true
        {
            return true
        }
        if key == "q", modifiers == .command, onQuit?() == true { return true }
        // A menu bar app has no File menu that would provide it.
        if styleMask.contains(.closable), modifiers == .command, key == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
