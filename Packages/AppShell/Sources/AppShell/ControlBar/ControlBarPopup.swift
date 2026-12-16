import AppKit
import SwiftUI

extension View {
    /// Shows `content` in a small panel above this view. A SwiftUI popover would take the keyboard from the canvas and
    /// appear in recordings.
    func controlBarPopup(
        isPresented: Binding<Bool>,
        exclusions: CaptureExclusions,
        @ViewBuilder content: () -> some View
    ) -> some View {
        background(PopupAnchor(isPresented: isPresented, exclusions: exclusions, content: AnyView(content())))
    }
}

private struct PopupAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    let exclusions: CaptureExclusions
    let content: AnyView

    func makeNSView(context: Context) -> AnchorView { AnchorView(exclusions: exclusions) }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.onDismiss = { isPresented = false }
        view.popupContent = content
        view.setPresented(isPresented)
        view.updatePopup()
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.setPresented(false) }

    final class AnchorView: NSView {
        var onDismiss: () -> Void = {}
        var popupContent = AnyView(EmptyView())
        private let exclusions: CaptureExclusions
        private var popup: FloatingPanel?
        private var monitors: [Any] = []

        init(exclusions: CaptureExclusions) {
            self.exclusions = exclusions
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { setPresented(false) }
        }

        func setPresented(_ isPresented: Bool) {
            guard isPresented != (popup != nil) else { return }
            if isPresented { open() } else { close() }
        }

        private func open() {
            guard let window else { return }
            let popup = FloatingPanel(level: .controlBarPopup, content: decoratedContent)
            popup.title = "Options"
            self.popup = popup
            place(popup.frame.size)
            window.addChildWindow(popup, ordered: .above)
            popup.orderFrontRegardless()
            exclusions.add(popup)

            let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
            let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                self?.clicked(event)
                return event
            }
            // Clicks in other apps. Needs no permission, unlike watching keys.
            let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in self?.onDismiss() }
            monitors = [local, global].compactMap(\.self)
        }

        func updatePopup() { popup?.update(decoratedContent) }

        private var decoratedContent: some View {
            popupContent
                .padding(10)
                .fixedSize()
                .background(PanelBackground(cornerRadius: 12))
                .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.place($0) }
        }

        private func place(_ size: CGSize) {
            guard let popup, let window, let screen = window.screen ?? NSScreen.main, size.width > 0 else { return }
            let anchor = window.convertToScreen(convert(bounds, to: nil))
            let origin = Self.origin(of: size, at: anchor, bar: window.frame, in: screen.visibleFrame)
            popup.setFrame(CGRect(origin: origin, size: size), display: true)
        }

        private func close() {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            guard let popup else { return }
            exclusions.remove(popup)
            popup.parent?.removeChildWindow(popup)
            popup.close()
            self.popup = nil
        }

        private func clicked(_ event: NSEvent) {
            if event.window === popup { return }
            // The button itself decides what a click on it does.
            if event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) { return }
            onDismiss()
        }

        /// Above the bar, or below it if there is no room.
        private static func origin(of size: CGSize, at anchor: CGRect, bar: CGRect, in area: CGRect) -> CGPoint {
            let gap: CGFloat = 6
            let above = bar.maxY + gap
            let y = above + size.height <= area.maxY ? above : bar.minY - gap - size.height
            let x = min(max(anchor.midX - size.width / 2, area.minX + gap), area.maxX - size.width - gap)
            return CGPoint(x: x, y: y)
        }
    }
}
