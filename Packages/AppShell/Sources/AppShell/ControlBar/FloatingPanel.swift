import AppKit
import SwiftUI

/// A panel for controls that never takes the keyboard from the app in front or from the canvas.
final class FloatingPanel: NSPanel {
    init(level: NSWindow.Level, content: some View) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .utilityWindow
        allowsToolTipsWhenApplicationIsInactive = true
        self.level = level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = HostingView(rootView: AnyView(content))
        // The owner of the panel decides its size.
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        setContentSize(host.fittingSize)
    }

    /// Shows newer values of the same content.
    func update(_ content: some View) { (contentView as? HostingView)?.rootView = AnyView(content) }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    private final class HostingView: NSHostingView<AnyView> {
        /// The panel is never key, so without this the first click on a button would do nothing.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

/// The blurred background of the bar and its popups.
struct PanelBackground: View {
    var cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Blur(cornerRadius: cornerRadius)
            .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
    }

    /// SwiftUI's materials look inactive in a window that is never key.
    private struct Blur: NSViewRepresentable {
        let cornerRadius: CGFloat

        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.material = .popover
            view.blendingMode = .behindWindow
            view.state = .active
            let radius = cornerRadius
            let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            view.maskImage = mask
            return view
        }

        func updateNSView(_ view: NSVisualEffectView, context: Context) {}
    }
}
