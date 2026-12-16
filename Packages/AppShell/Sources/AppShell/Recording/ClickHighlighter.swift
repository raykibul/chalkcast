import AppKit
import QuartzCore

/// Draws a ring where the teacher clicks (spec R11). Viewers see these windows.
///
/// Only clicks in other apps count: a click on the drawing overlay draws, and one on Chalkcast's controls is not part
/// of the lesson. Watching mouse buttons, unlike keys, needs no permission.
@MainActor
final class ClickHighlighter {
    static let diameter: CGFloat = 56

    private var monitor: Any?
    private(set) var panels: [RecordingPanel] = []
    private var next = 0
    private let recordedWindows: RecordedWindows
    private let orderFront: @MainActor (NSWindow) -> Void
    /// Enough for the fastest clicks.
    private static let count = 3

    init(recordedWindows: RecordedWindows, orderFront: @escaping @MainActor (NSWindow) -> Void) {
        self.recordedWindows = recordedWindows
        self.orderFront = orderFront
    }

    isolated deinit { stop() }

    func start(isEnabled: @escaping @MainActor () -> Bool) {
        guard monitor == nil else { return }
        // Made before the first click, which the video would miss otherwise.
        while panels.count < Self.count { makePanel() }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if isEnabled() { self?.showRing(at: NSEvent.mouseLocation) }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for panel in panels { panel.close() }
        panels = []
    }

    /// `point` in AppKit coordinates.
    func showRing(at point: CGPoint) {
        let panel = nextPanel()
        guard let ring = panel.contentView as? RingView else { return }
        let side = Self.diameter + 16
        panel.setFrame(CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side), display: true)
        orderFront(panel)
        ring.play { [weak panel] in panel?.orderOut(nil) }
    }

    private func nextPanel() -> RecordingPanel {
        while panels.count < Self.count { makePanel() }
        next = (next + 1) % panels.count
        return panels[next]
    }

    private func makePanel() {
        let panel = RecordingPanel(.clickThrough, title: "Click Highlight", level: .cameraBubble)
        panel.animationBehavior = .none
        panel.contentView = RingView()
        recordedWindows.add(panel)
        panels.append(panel)
    }

    private final class RingView: NSView {
        private let ring = CAShapeLayer()
        private var plays = 0

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            ring.fillColor = NSColor.systemYellow.withAlphaComponent(0.35).cgColor
            ring.strokeColor = NSColor.systemYellow.cgColor
            ring.lineWidth = 4
            ring.opacity = 0
            layer?.addSublayer(ring)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.frame = bounds
            let side = ClickHighlighter.diameter
            ring.path = CGPath(
                ellipseIn: CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side),
                transform: nil
            )
            CATransaction.commit()
        }

        func play(completion: @escaping @MainActor () -> Void) {
            layoutSubtreeIfNeeded()
            plays += 1
            let current = plays
            // Long enough to be seen at 30 frames per second.
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 1, 0]
            fade.keyTimes = [0, 0.5, 1]
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0.4
            grow.toValue = 1
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let group = CAAnimationGroup()
            group.animations = [fade, grow]
            group.duration = 0.6
            ring.add(group, forKey: "click")
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.65))
                if self?.plays == current { completion() }
            }
        }
    }
}

/// A frame around the recorded region, so the teacher sees what viewers see. Not part of the video.
@MainActor
final class RegionFrame {
    let panel = RecordingPanel(.clickThrough, title: "Recorded Area", level: .cameraBubble)
    private let orderFront: @MainActor (NSWindow) -> Void

    init(orderFront: @escaping @MainActor (NSWindow) -> Void) {
        self.orderFront = orderFront
        panel.animationBehavior = .none
        panel.contentView = FrameView()
    }

    isolated deinit { panel.close() }

    func show(around area: CGRect) {
        panel.setFrame(area.insetBy(dx: -4, dy: -4), display: true)
        orderFront(panel)
    }

    func hide() { panel.orderOut(nil) }

    private final class FrameView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            path.lineWidth = 3
            NSColor.black.withAlphaComponent(0.35).setStroke()
            path.stroke()
            path.lineWidth = 2
            path.setLineDash([8, 6], count: 2, phase: 0)
            NSColor.white.setStroke()
            path.stroke()
        }
    }
}
