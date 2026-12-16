import AppKit
import SwiftUI

/// Thumbnail strip with a playhead and two trim handles.
struct TrimTimeline: NSViewRepresentable {
    let model: ReviewModel

    let takesFocus: Bool

    func makeNSView(context: Context) -> TrimTimelineView {
        let view = TrimTimelineView(model: model)
        view.takesFocus = takesFocus
        return view
    }

    func updateNSView(_ view: TrimTimelineView, context: Context) {
        view.state = .init(
            trim: model.trim,
            keptStart: model.plan?.keptRange.start.seconds,
            playhead: model.currentTime,
            frames: Dictionary(model.frames.map { ($0.id, $0.image) }, uniquingKeysWith: { $1 }),
            isEnabled: model.canEdit
        )
    }
}

/// The strip itself moves the playhead; its handles are subviews, so that each can have the keyboard focus and is a
/// slider of its own for VoiceOver.
final class TrimTimelineView: NSView {
    struct State {
        var trim: TrimSelection
        /// Where a quick cut really starts, if known.
        var keptStart: TimeInterval?
        var playhead: TimeInterval
        var frames: [Int: CGImage]
        var isEnabled: Bool
    }

    var state: State {
        didSet {
            needsDisplay = true
            let moved = state.trim != oldValue.trim
            if moved { needsLayout = true }
            if moved || state.isEnabled != oldValue.isEnabled {
                for handle in [startHandle, endHandle] { handle.refresh() }
            }
            if !state.isEnabled, oldValue.isEnabled, window?.firstResponder is TrimHandleView {
                window?.makeFirstResponder(self)
            }
        }
    }

    let startHandle = TrimHandleView(edge: .start)
    let endHandle = TrimHandleView(edge: .end)
    private let model: ReviewModel

    init(model: ReviewModel) {
        self.model = model
        state = State(trim: model.trim, playhead: 0, frames: [:], isEnabled: model.canEdit)
        super.init(frame: .zero)
        for handle in [startHandle, endHandle] {
            handle.timeline = self
            addSubview(handle)
        }
        toolTip = "Click or drag to move through the recording. Press I or O to trim at the playhead."
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel("Playback position")
        setAccessibilityChildren([startHandle, endHandle])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var geometry: TimelineGeometry { TimelineGeometry(width: bounds.width, duration: state.trim.duration) }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 56) }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let width = TimelineGeometry.handleWidth
        startHandle.frame = CGRect(
            x: geometry.x(of: state.trim.start) - width,
            y: 0,
            width: width,
            height: bounds.height
        )
        endHandle.frame = CGRect(x: geometry.x(of: state.trim.end), y: 0, width: width, height: bounds.height)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        let strip = CGRect(
            x: geometry.strip.lowerBound,
            y: 3,
            width: geometry.strip.upperBound - geometry.strip.lowerBound,
            height: bounds.height - 6
        )
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: strip, xRadius: 3, yRadius: 3).addClip()
        NSColor.quaternarySystemFill.setFill()
        strip.fill()
        drawFrames(in: strip)
        drawRemovedParts(in: strip)
        NSGraphicsContext.restoreGraphicsState()
        drawBracket()
        drawPlayhead()
    }

    private func drawFrames(in strip: CGRect) {
        guard let sample = state.frames.values.first, sample.height > 0 else { return }
        let size = CGSize(
            width: max(20, strip.height * CGFloat(sample.width) / CGFloat(sample.height)),
            height: strip.height
        )
        var x = strip.minX
        while x < strip.maxX {
            let middle = min((x + size.width / 2 - strip.minX) / strip.width, 0.999)
            let wanted = Int(middle * Double(ReviewModel.frameCount))
            if let nearest = state.frames.keys.min(by: { (abs($0 - wanted), $0) < (abs($1 - wanted), $1) }),
                let image = state.frames[nearest]
            {
                NSImage(cgImage: image, size: size).draw(
                    in: CGRect(x: x, y: strip.minY, width: size.width, height: size.height),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1,
                    respectFlipped: true,
                    hints: nil
                )
            }
            x += size.width
        }
    }

    private func drawRemovedParts(in strip: CGRect) {
        let (start, end) = (geometry.x(of: state.trim.start), geometry.x(of: state.trim.end))
        let kept = min(start, geometry.x(of: state.keptStart ?? state.trim.start))
        NSColor.black.withAlphaComponent(0.6).setFill()
        CGRect(x: strip.minX, y: strip.minY, width: kept - strip.minX, height: strip.height).fill(using: .sourceOver)
        CGRect(x: end, y: strip.minY, width: strip.maxX - end, height: strip.height).fill(using: .sourceOver)
        // Kept although it lies before the chosen start.
        guard start - kept > 1 else { return }
        let extra = CGRect(x: kept, y: strip.minY, width: start - kept, height: strip.height)
        NSGraphicsContext.saveGraphicsState()
        extra.clip()
        NSColor.black.withAlphaComponent(0.25).setFill()
        extra.fill(using: .sourceOver)
        NSColor.systemYellow.withAlphaComponent(0.8).setStroke()
        let stripes = NSBezierPath()
        stripes.lineWidth = 2
        for x in stride(from: extra.minX - extra.height, to: extra.maxX, by: 8) {
            stripes.move(to: CGPoint(x: x, y: extra.maxY))
            stripes.line(to: CGPoint(x: x + extra.height, y: extra.minY))
        }
        stripes.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBracket() {
        guard state.trim.isTrimmed else { return }
        let (start, end) = (geometry.x(of: state.trim.start), geometry.x(of: state.trim.end))
        NSColor.systemYellow.setFill()
        CGRect(x: start - 1, y: 0, width: end - start + 2, height: 3).fill()
        CGRect(x: start - 1, y: bounds.height - 3, width: end - start + 2, height: 3).fill()
    }

    private func drawPlayhead() {
        let line = CGRect(x: geometry.x(of: state.playhead) - 1, y: 0, width: 2, height: bounds.height)
        NSColor.black.withAlphaComponent(0.5).setFill()
        line.insetBy(dx: -1, dy: 0).fill(using: .sourceOver)
        NSColor.white.setFill()
        line.fill()
    }

    // MARK: - Mouse and keyboard

    /// Takes the keyboard focus when the window opens.
    var takesFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard takesFocus, let window else { return }
        takesFocus = false
        // After SwiftUI has chosen its own first field.
        Task { window.makeFirstResponder(self) }
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill() }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        model.pause()
        scrub(event)
    }

    override func mouseDragged(with event: NSEvent) { scrub(event) }

    private func scrub(_ event: NSEvent) {
        model.seek(to: geometry.time(at: convert(event.locationInWindow, from: nil).x))
    }

    fileprivate func drag(_ edge: TrimHandleView.Edge, with event: NSEvent, grip: CGFloat) {
        let x = convert(event.locationInWindow, from: nil).x - grip
        switch edge {
        case .start: model.moveTrimStart(to: geometry.time(at: x))
        case .end: model.moveTrimEnd(to: geometry.time(at: x))
        }
    }

    /// Distance between the pointer and the edge it drags, so the handle does not jump when grabbed.
    fileprivate func grip(_ edge: TrimHandleView.Edge, with event: NSEvent) -> CGFloat {
        let time = edge == .start ? state.trim.start : state.trim.end
        return convert(event.locationInWindow, from: nil).x - geometry.x(of: time)
    }

    fileprivate func nudge(_ edge: TrimHandleView.Edge, by seconds: TimeInterval) {
        switch edge {
        case .start: model.moveTrimStart(to: model.trim.start + seconds)
        case .end: model.moveTrimEnd(to: model.trim.end + seconds)
        }
    }

    override func keyDown(with event: NSEvent) {
        if handle(event, arrows: { model.step(by: $0) }) { return }
        super.keyDown(with: event)
    }

    /// Keys shared by the strip and its handles. Arrows move by a tenth of a second, with Shift by a second.
    fileprivate func handle(_ event: NSEvent, arrows move: (TimeInterval) -> Void) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option, .control]) else { return false }
        let step: TimeInterval = event.modifierFlags.contains(.shift) ? 1 : 0.1
        switch event.specialKey {
        case .leftArrow: move(-step)
        case .rightArrow: move(step)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ": model.togglePlayback()
            case "i": model.moveTrimStart(to: model.currentTime)
            case "o": model.moveTrimEnd(to: model.currentTime)
            default: return false
            }
        }
        return true
    }

    // MARK: - Accessibility

    override func accessibilityValue() -> Any? { TimeText.spoken(state.playhead, tenths: true) }

    override func accessibilityPerformIncrement() -> Bool {
        model.step(by: 1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        model.step(by: -1)
        return true
    }
}

final class TrimHandleView: NSView {
    enum Edge { case start, end }

    fileprivate weak var timeline: TrimTimelineView?
    private let edge: Edge
    private var grip: CGFloat = 0

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        let name = edge == .start ? "start" : "end"
        toolTip =
            "Drag to cut the \(name). With the handle selected, use the arrow keys; hold Shift for whole seconds."
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(edge == .start ? "Trim start" : "Trim end")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var isEnabled: Bool { timeline?.state.isEnabled ?? false }

    fileprivate func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .resizeLeftRight) } }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }

    private var shape: NSBezierPath {
        // Rounded on the outer side only; the part that sticks out is clipped.
        let extended = CGRect(
            x: edge == .start ? 0 : -6,
            y: 0,
            width: bounds.width + 6,
            height: bounds.height
        )
        return NSBezierPath(roundedRect: extended, xRadius: 5, yRadius: 5)
    }

    override func draw(_ dirtyRect: NSRect) {
        let isTrimmed = timeline?.state.trim.isTrimmed == true
        bounds.clip()
        (isTrimmed ? NSColor.systemYellow : .tertiaryLabelColor).setFill()
        shape.fill()
        let mark = NSBezierPath()
        let (x, y) = (bounds.midX, bounds.midY)
        let reach: CGFloat = edge == .start ? 2 : -2
        mark.move(to: CGPoint(x: x + reach, y: y - 6))
        mark.line(to: CGPoint(x: x - reach, y: y))
        mark.line(to: CGPoint(x: x + reach, y: y + 6))
        mark.lineWidth = 2.5
        mark.lineCapStyle = .round
        mark.lineJoinStyle = .round
        (isTrimmed ? NSColor.black.withAlphaComponent(0.75) : .windowBackgroundColor).setStroke()
        mark.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let timeline else { return }
        window?.makeFirstResponder(self)
        grip = timeline.grip(edge, with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isEnabled { timeline?.drag(edge, with: event, grip: grip) }
    }

    override func keyDown(with event: NSEvent) {
        if timeline?.handle(event, arrows: { timeline?.nudge(edge, by: $0) }) == true { return }
        super.keyDown(with: event)
    }

    // MARK: - Accessibility

    override func isAccessibilityEnabled() -> Bool { isEnabled }

    override func accessibilityValue() -> Any? {
        guard let trim = timeline?.state.trim else { return nil }
        return TimeText.spoken(edge == .start ? trim.start : trim.end, tenths: true)
    }

    override func accessibilityPerformIncrement() -> Bool {
        timeline?.nudge(edge, by: 1)
        return isEnabled
    }

    override func accessibilityPerformDecrement() -> Bool {
        timeline?.nudge(edge, by: -1)
        return isEnabled
    }
}
