import AnnotationKit
import AppKit
import Metal
import Observation
import QuartzCore

/// Shows a `ToolController`'s document and live content, and feeds it mouse, tablet and keyboard input.
///
/// Use it as the content view of a transparent overlay panel or, with a `background`, of a whiteboard window. It
/// follows every change of the controller and its document by itself. Requirements for the window:
/// - `isOpaque = false`, `backgroundColor = .clear`, `hasShadow = false` for an overlay.
/// - Set `ignoresMouseEvents = false` explicitly in draw mode. If it was never set, macOS lets clicks on fully
///   transparent pixels through to the app below. Set it to true for pointer mode.
/// - `canBecomeKey` must return true (a borderless panel returns false), or keys and typing do not arrive.
/// - Call `ToolController.endDrawing()` when leaving draw mode.
public final class CanvasLayerView: NSView {
    public let controller: ToolController

    /// Nil for a transparent overlay.
    public var background: BoardBackground? { didSet { setNeedsFrame() } }

    /// Receives the keys that the controller does not handle: `.exit`, `.nextPage` and `.previousPage`.
    public var onAction: ((DrawModeAction) -> Void)?

    private let renderer: any CanvasRenderer
    private var loop: RenderLoop?
    private var isFrameScheduled = false
    private var isObserving = false
    private var shownTool: Tool?
    private(set) var textEditor: CanvasTextEditor?
    /// Number of frames handed to the render loop, for tests.
    private(set) var submittedFrameCount = 0

    /// Draws with Metal, or with Core Graphics if this Mac has no usable GPU or `usesMetal` is false.
    public convenience init(controller: ToolController, background: BoardBackground? = nil, usesMetal: Bool = true) {
        self.init(
            controller: controller,
            background: background,
            renderer: Self.makeRenderer(usesMetal: usesMetal)
        )
    }

    init(controller: ToolController, background: BoardBackground?, renderer: any CanvasRenderer) {
        self.controller = controller
        self.background = background
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityLabel("Drawing canvas")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { loop?.shutDown() }

    private static func makeRenderer(usesMetal: Bool) -> any CanvasRenderer {
        if usesMetal, let device = MTLCreateSystemDefaultDevice() {
            do {
                return try MetalCanvasRenderer(device: device)
            } catch {
                log.error("Metal is not usable, drawing on the CPU: \(error)")
            }
        }
        return CoreGraphicsCanvasRenderer()
    }

    // MARK: View

    public override var isFlipped: Bool { true }
    public override var isOpaque: Bool { background != nil }
    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func makeBackingLayer() -> CALayer {
        let layer = renderer.makeLayer()
        // Until the next frame arrives, old content stays at its place instead of being stretched.
        layer.contentsGravity = .topLeft
        let loop = RenderLoop(renderer: renderer, layer: layer) { [weak controller] in
            Task { @MainActor in controller?.removeExpiredStrokes(at: CACurrentMediaTime()) }
        }
        self.loop = loop
        return layer
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, let loop else {
            loop?.pause()
            return
        }
        // This link follows the window to other displays and their refresh rates.
        loop.start(with: displayLink(target: loop, selector: #selector(RenderLoop.tick)))
        updateScale()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        setNeedsFrame()
    }

    private func updateScale() {
        guard let window else { return }
        layer?.contentsScale = window.backingScaleFactor
        setNeedsFrame()
    }

    // MARK: Frames

    /// Asks for a frame after the current event.
    private func setNeedsFrame() {
        guard !isFrameScheduled else { return }
        isFrameScheduled = true
        Task { @MainActor [weak self] in
            guard let self, self.isFrameScheduled else { return }
            self.submitFrame()
        }
    }

    /// Takes a snapshot of the controller and hands it to the render thread.
    func submitFrame() {
        isFrameScheduled = false
        let scene: CanvasScene
        if isObserving {
            // The last observation has not fired, so it still covers everything.
            scene = CanvasScene(controller: controller, background: background)
            updateTextEditor(controller.textSession)
            updateCursor(controller.tool)
        } else {
            isObserving = true
            var session: TextEditingSession?
            var tool = Tool.pen
            scene = withObservationTracking {
                session = controller.textSession
                tool = controller.tool
                return CanvasScene(controller: controller, background: background)
            } onChange: { [weak self] in
                // All observed objects live on the main actor, so their changes are reported there.
                MainActor.assumeIsolated {
                    self?.isObserving = false
                    self?.setNeedsFrame()
                }
            }
            updateTextEditor(session)
            updateCursor(tool)
        }
        guard let window else { return }
        submittedFrameCount += 1
        loop?.submit(
            .init(scene: scene, viewport: CanvasViewport(size: bounds.size, scale: window.backingScaleFactor))
        )
    }

    // MARK: Text

    private func updateTextEditor(_ session: TextEditingSession?) {
        if let textEditor, textEditor.figureID == session?.figure.id, let session {
            if session.figure.style != textEditor.style { textEditor.show(session) }
            // A click just beside the text went to the canvas, but it edits the same text again.
            if let window, window.firstResponder === self { window.makeFirstResponder(textEditor) }
            return
        }
        if let old = textEditor {
            textEditor = nil
            let hadFocus = window?.firstResponder === old
            old.removeFromSuperview()
            if hadFocus { window?.makeFirstResponder(self) }
        }
        guard let session else { return }
        let editor = CanvasTextEditor(controller: controller, session: session)
        textEditor = editor
        addSubview(editor)
        window?.makeFirstResponder(editor)
    }

    // MARK: Pointer input

    private func input(_ event: NSEvent) -> PointerInput {
        PointerInput(
            location: convert(event.locationInWindow, from: nil),
            pressure: Self.pressure(of: event),
            timestamp: event.timestamp,
            modifiers: InputModifiers(event.modifierFlags),
            clickCount: event.type == .tabletPoint ? 1 : event.clickCount
        )
    }

    /// Only tablets (and Apple Pencil through Sidecar) give useful pressure. A Force Touch trackpad also reports
    /// some, but lines drawn with it should have a constant width.
    private static func pressure(of event: NSEvent) -> Float {
        event.type == .tabletPoint || event.subtype == .tabletPoint ? event.pressure : 1
    }

    public override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        controller.pointerDown(input(event))
        submitFrame()
    }

    public override func mouseDragged(with event: NSEvent) {
        controller.pointerMoved(input(event))
        submitFrame()
    }

    public override func mouseUp(with event: NSEvent) {
        controller.pointerUp(input(event))
        submitFrame()
    }

    public override func tabletPoint(with event: NSEvent) {
        // Separate tablet events arrive between mouse events and only add precision to a running stroke.
        guard event.pressure > 0 else { return }
        controller.pointerMoved(input(event))
    }

    public override func mouseMoved(with event: NSEvent) {
        controller.pointerHovered(convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) { controller.pointerHovered(nil) }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let options: NSTrackingArea.Options = [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    private func updateCursor(_ tool: Tool) {
        guard tool != shownTool else { return }
        shownTool = tool
        window?.invalidateCursorRects(for: self)
    }

    public override func resetCursorRects() {
        let cursor: NSCursor =
            switch controller.tool {
            case .select: .arrow
            case .text: .iBeam
            default: .crosshair
            }
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Keyboard input

    public override func flagsChanged(with event: NSEvent) {
        controller.modifiersChanged(InputModifiers(event.modifierFlags))
        super.flagsChanged(with: event)
    }

    public override func keyDown(with event: NSEvent) {
        // Other plain keys are ignored: passing them on would play the alert sound in the middle of a lesson.
        let hasShortcutModifier = !event.modifierFlags.isDisjoint(with: [.command, .control])
        if !handleKey(event), hasShortcutModifier { super.keyDown(with: event) }
    }

    /// ⌘Z arrives here before any menu sees it.
    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command), handleKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let key: DrawModeAction.Key
        switch event.keyCode {
        case 53: key = .escape
        case 51, 117: key = .delete
        case 123: key = .leftArrow
        case 124: key = .rightArrow
        default:
            guard let character = event.charactersIgnoringModifiers?.first else { return false }
            key = .character(character)
        }
        guard let action = DrawModeAction(key: key, modifiers: InputModifiers(event.modifierFlags)) else {
            return false
        }
        if !controller.perform(action) { onAction?(action) }
        return true
    }
}

extension InputModifiers {
    /// Caps Lock and the flag that comes with arrow keys are left out.
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.shift) { insert(.shift) }
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
    }
}
