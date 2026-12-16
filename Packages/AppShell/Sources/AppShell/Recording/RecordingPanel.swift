import AppKit
import SwiftUI

/// Window for the recording feature's own controls. Lies above the drawing overlay, and never activates Chalkcast, so
/// the app being taught stays in front.
final class RecordingPanel: NSPanel {
    enum Kind {
        /// Borderless and only as large as its content.
        case floating
        /// Borderless, lets every click through and never takes the keyboard.
        case clickThrough
        /// With a title bar and close button.
        case titled
    }

    /// The window was closed or Esc was pressed.
    var onCancel: () -> Void = {}
    private let takesKeyboard: Bool

    init(_ kind: Kind, title: String, level: NSWindow.Level = .controlBarPopup) {
        takesKeyboard = kind != .clickThrough
        let style: NSWindow.StyleMask =
            kind == .titled
            ? [.titled, .closable, .fullSizeContentView, .nonactivatingPanel] : [.borderless, .nonactivatingPanel]
        // Not deferred: the window needs its number at once to be kept out of recordings.
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        self.title = title
        self.level = level
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        allowsToolTipsWhenApplicationIsInactive = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        if kind == .titled {
            titleVisibility = .hidden
            titlebarAppearsTransparent = true
            isMovableByWindowBackground = true
        } else {
            isOpaque = false
            backgroundColor = .clear
            hasShadow = kind == .floating
            ignoresMouseEvents = kind == .clickThrough
            animationBehavior = .utilityWindow
        }
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func cancelOperation(_ sender: Any?) { onCancel() }

    override func close() {
        super.close()
        onCancel()
    }

    /// Replaces the content and takes on its size.
    func setContent(_ content: some View) {
        let background = styleMask.contains(.titled) ? Color(nsColor: .windowBackgroundColor) : .clear
        let host = FirstMouseHostingView(rootView: AnyView(content.background(background)))
        // The title bar is invisible; the content may use its space.
        host.safeAreaRegions = []
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        fitContent()
    }

    func fitContent() {
        guard let contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        // The top edge stays where it is when the content grows or shrinks.
        let size = contentView.fittingSize
        setFrame(
            CGRect(x: frame.minX, y: frame.maxY - size.height, width: size.width, height: size.height),
            display: true
        )
    }

    /// Centers the panel on `area`, in AppKit coordinates, without leaving `screen`.
    func center(on area: CGRect, within screen: CGRect) {
        let x = min(max(area.midX - frame.width / 2, screen.minX + 12), screen.maxX - frame.width - 12)
        let y = min(max(area.midY - frame.height / 2, screen.minY + 12), screen.maxY - frame.height - 12)
        setFrameOrigin(CGPoint(x: x.rounded(), y: y.rounded()))
    }

    private final class FirstMouseHostingView: NSHostingView<AnyView> {
        /// The panel is often not key; without this the first click on a button would do nothing.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

/// Rounded, blurred background for the borderless panels.
struct HUDBackground: ViewModifier {
    var cornerRadius: CGFloat = 16

    func body(content: Content) -> some View {
        content.background(PanelBackground(cornerRadius: cornerRadius))
    }
}

extension View {
    func hudBackground(cornerRadius: CGFloat = 16) -> some View { modifier(HUDBackground(cornerRadius: cornerRadius)) }

    /// Tells VoiceOver about something that just appeared.
    func announce(_ text: String) -> some View { onAppear { Accessibility.announce(text) } }
}

@MainActor
enum Accessibility {
    static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }
}
