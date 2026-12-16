import AppKit
import PlatformKit
import SwiftUI

/// Dims every display and lets the teacher drag a rectangle.
///
/// These windows catch the whole screen's clicks, so they always go away: on Return and Esc, when another app takes the
/// keyboard, and when displays change.
@MainActor
final class RegionSelector {
    private let exclusions: CaptureExclusions
    private let orderFront: @MainActor (NSWindow) -> Void
    private(set) var views: [RegionSelectorView] = []
    private var panels: [NSPanel] = []
    private var completion: ((SavedRegion?) -> Void)?

    init(exclusions: CaptureExclusions, orderFront: @escaping @MainActor (NSWindow) -> Void) {
        self.exclusions = exclusions
        self.orderFront = orderFront
    }

    var isOpen: Bool { completion != nil }

    /// Calls `completion` exactly once, with nil when cancelled.
    func open(
        on displays: [RecordableDisplay],
        startingWith region: SavedRegion?,
        completion: @escaping (SavedRegion?) -> Void
    ) {
        finish(with: nil)
        guard !displays.isEmpty else { return completion(nil) }
        self.completion = completion
        for display in displays {
            let panel = SelectorPanel(covering: display.frame)
            let view = RegionSelectorView(
                display: display,
                rect: region?.displayUUID == display.uuid ? region?.rect : nil
            )
            view.onBegin = { [weak self, weak view] in
                // One rectangle at a time, on whichever display the teacher drags.
                for other in self?.views ?? [] where other !== view { other.clear() }
            }
            view.onConfirm = { [weak self] rect in
                self?.finish(with: SavedRegion(displayUUID: display.uuid, rect: rect))
            }
            view.onCancel = { [weak self] in self?.finish(with: nil) }
            panel.contentView = view
            exclusions.add(panel)
            panels.append(panel)
            views.append(view)
            orderFront(panel)
        }
        let first =
            views.firstIndex { $0.selection.rect != nil } ?? displays.firstIndex { display in
                NSMouseInRect(NSEvent.mouseLocation, display.frame, false)
            } ?? 0
        if panels[first].isVisible {
            panels[first].makeKey()
            panels[first].makeFirstResponder(views[first])
        }
        for name in [NSWindow.didResignKeyNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
    }

    func cancel() { finish(with: nil) }

    @objc private func interrupted(_ notification: Notification) {
        if notification.name == NSWindow.didResignKeyNotification {
            guard panels.contains(where: { $0 === notification.object as? NSWindow }) else { return }
            // Clicking another display moves the keyboard between our own windows.
            Task { if !panels.contains(where: \.isKeyWindow) { finish(with: nil) } }
        } else {
            finish(with: nil)
        }
    }

    private func finish(with region: SavedRegion?) {
        guard let completion else { return }
        self.completion = nil
        NotificationCenter.default.removeObserver(self)
        for panel in panels {
            exclusions.remove(panel)
            panel.close()
        }
        panels = []
        views = []
        completion(region)
    }

    private final class SelectorPanel: NSPanel {
        init(covering frame: CGRect) {
            super.init(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            title = "Choose Part of the Screen"
            level = .controlBarPopup
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
            isReleasedWhenClosed = false
            hidesOnDeactivate = false
            animationBehavior = .none
            acceptsMouseMovedEvents = true
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            setFrame(frame, display: false)
        }

        override var canBecomeKey: Bool { true }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }
}

/// Covers one display.
final class RegionSelectorView: NSView {
    private(set) var selection: RegionSelection
    var onBegin: () -> Void = {}
    var onConfirm: (CGRect) -> Void = { _ in }
    var onCancel: () -> Void = {}

    private let display: RecordableDisplay
    private var toolbar: NSHostingView<RegionToolbar>?

    init(display: RecordableDisplay, rect: CGRect?) {
        self.display = display
        selection = RegionSelection(bounds: display.frame.size, rect: rect)
        super.init(frame: CGRect(origin: .zero, size: display.frame.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Choose part of \(display.name) to record")
        setAccessibilityHelp(
            "Drag to choose. Arrow keys move, with Option they resize, with Shift in larger steps. Return confirms, Escape cancels."
        )
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func clear() {
        selection.clear()
        update()
    }

    private func confirm() {
        if let rect = selection.rect, !selection.isDragging { onConfirm(rect) }
    }

    private func update() {
        needsDisplay = true
        let view = RegionToolbar(
            size: selection.rect?.size,
            confirm: { [weak self] in self?.confirm() },
            cancel: { [weak self] in self?.onCancel() }
        )
        if let toolbar {
            toolbar.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            addSubview(host)
            toolbar = host
        }
        toolbar?.isHidden = selection.isDragging
        layoutToolbar()
        setAccessibilityValue(
            selection.rect.map { "\(Int($0.width)) by \(Int($0.height)) points" } ?? "Nothing chosen"
        )
    }

    private func layoutToolbar() {
        guard let toolbar else { return }
        let size = toolbar.fittingSize
        let area = selection.rect ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
        // Below the rectangle, else above it, else inside at the bottom.
        let gap: CGFloat = 14
        var y = area.maxY + gap
        if y + size.height > bounds.height - 80 { y = area.minY - gap - size.height }
        if y < 40 { y = area.maxY - gap - size.height }
        let x = min(max(area.midX - size.width / 2, 12), bounds.width - size.width - 12)
        toolbar.frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.45).setFill()
        let dimmed = NSBezierPath(rect: bounds)
        if let rect = selection.rect { dimmed.append(NSBezierPath(rect: rect)) }
        dimmed.windingRule = .evenOdd
        dimmed.fill()
        guard let rect = selection.rect else { return }

        // A window lets clicks through where it is fully transparent.
        NSColor.black.withAlphaComponent(0.01).setFill()
        rect.fill()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: -0.75, dy: -0.75))
        border.lineWidth = 1.5
        border.stroke()
        for handle in RegionSelection.Handle.allCases {
            let center = RegionSelection.center(of: handle, in: rect)
            let dot = NSBezierPath(ovalIn: CGRect(x: center.x - 5, y: center.y - 5, width: 10, height: 10))
            NSColor.white.setFill()
            dot.fill()
            NSColor.controlAccentColor.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
    }

    // MARK: Mouse

    private func point(of event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = point(of: event)
        if event.clickCount == 2, selection.part(at: point) == .inside { return confirm() }
        onBegin()
        selection.beginDrag(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        selection.continueDrag(to: point(of: event))
        update()
    }

    override func mouseUp(with event: NSEvent) {
        selection.endDrag()
        update()
        updateCursor(at: point(of: event))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let options: NSTrackingArea.Options = [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: point(of: event)) }
    override func mouseMoved(with event: NSEvent) { updateCursor(at: point(of: event)) }

    private func updateCursor(at point: CGPoint) {
        if let toolbar, !toolbar.isHidden, toolbar.frame.contains(point) { return NSCursor.arrow.set() }
        switch selection.part(at: point) {
        case .outside: NSCursor.crosshair.set()
        case .inside: NSCursor.openHand.set()
        case .handle(let handle): NSCursor.frameResize(position: handle.resizePosition, directions: .all).set()
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let resizing = event.modifierFlags.contains(.option)
        switch event.specialKey {
        case .leftArrow: nudge(x: -step, y: 0, resizing: resizing)
        case .rightArrow: nudge(x: step, y: 0, resizing: resizing)
        case .upArrow: nudge(x: 0, y: -step, resizing: resizing)
        case .downArrow: nudge(x: 0, y: step, resizing: resizing)
        case .carriageReturn, .enter, .newline: confirm()
        default:
            // 53 is Esc, which has no `specialKey`.
            if event.keyCode == 53 { onCancel() } else { super.keyDown(with: event) }
        }
    }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    private func nudge(x: CGFloat, y: CGFloat, resizing: Bool) {
        if selection.rect == nil {
            onBegin()
            selection.selectMiddle()
        } else {
            selection.nudge(x: x, y: y, resizing: resizing)
        }
        update()
    }
}

extension RegionSelection.Handle {
    fileprivate var resizePosition: NSCursor.FrameResizePosition {
        switch self {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
    }
}

struct RegionToolbar: View {
    /// Nil while nothing is chosen.
    let size: CGSize?
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let size {
                Text("\(Int(size.width)) × \(Int(size.height))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Button("Cancel", action: cancel)
                Button("Use This Area", action: confirm).buttonStyle(.borderedProminent)
            } else {
                Label("Drag over the part of the screen to record", systemImage: "rectangle.dashed")
                Button("Cancel", action: cancel)
            }
        }
        .controlSize(.large)
        .padding(12)
        .hudBackground(cornerRadius: 14)
        .fixedSize()
        .padding(4)
    }
}
