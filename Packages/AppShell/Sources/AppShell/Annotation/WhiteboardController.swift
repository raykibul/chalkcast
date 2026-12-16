import AnnotationKit
import AnnotationRender
import AppKit
import Observation
import PlatformKit

/// The whiteboard and its window. `AnnotationCoordinator` decides when it is shown.
@MainActor
@Observable
final class WhiteboardController: NSObject, NSWindowDelegate {
    enum Style: Equatable {
        case window
        case fullScreen(displayID: String)
    }

    /// Nil while hidden.
    private(set) var style: Style?
    let controller = ToolController(document: CanvasDocument())
    /// Nil until the board is shown for the first time.
    private(set) var document: WhiteboardDocument?

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let store: WhiteboardStore
    @ObservationIgnored private(set) var panel: CanvasPanel?
    @ObservationIgnored private(set) var canvas: CanvasLayerView?
    /// Keeps clicks away from a full-screen board in pointer mode.
    @ObservationIgnored private let shield = ShieldView()

    /// False while recording, when the window may lie somewhere else than the teacher left it.
    @ObservationIgnored var savesFrame = true

    @ObservationIgnored var onMouseDown: () -> Void = {}
    @ObservationIgnored var onExit: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}

    init(settings: SettingsStore, store: WhiteboardStore) {
        self.settings = settings
        self.store = store
    }

    var isVisible: Bool { style != nil }
    var isFullScreen: Bool { if case .fullScreen = style { true } else { false } }

    // MARK: Pages

    func goToNextPage() {
        changePage { $0.goToNextPage() }
    }

    func goToPreviousPage() {
        changePage { $0.goToPreviousPage() }
    }

    func deletePage() {
        controller.cancelText()
        changePage { $0.deleteCurrentPage() }
    }

    private func changePage(_ change: (WhiteboardDocument) -> Void) {
        guard let document else { return }
        // Typed text may be all there is on the page, and belongs to it.
        controller.commitText()
        change(document)
        controller.switchDocument(to: document.currentPage)
        updateLook()
    }

    // MARK: Window

    /// Whether viewers of a recording see all of the board, or with a full-screen one, all that fits.
    func isOn(_ area: RecordedArea) -> Bool {
        switch style {
        case .fullScreen(let id): id == area.displayUUID
        case .window: panel.map { area.frame.contains($0.frame) } ?? false
        case nil: false
        }
    }

    /// Shows the board, or changes between window and full screen. `staysInside`: a window opens on `display` even if
    /// it was left on another one.
    func show(_ style: Style, on display: Display, staysInside: Bool = false) {
        let isOutside = staysInside && style == .window && panel.map { !display.frame.contains($0.frame) } ?? false
        guard self.style != style || panel == nil || isOutside else { return }
        let canvas = canvas ?? makeCanvas()
        closePanel()
        let panel: CanvasPanel
        switch style {
        case .fullScreen:
            panel = CanvasPanel(covering: display.frame, level: .whiteboard)
        case .window:
            let saved = settings.whiteboardWindowFrame
            let frame = Self.windowFrame(
                saved: staysInside ? saved.flatMap { display.frame.contains($0) ? $0 : nil } : saved,
                on: display,
                all: Display.connected
            )
            panel = CanvasPanel(title: "Whiteboard", frame: frame)
            panel.delegate = self
        }
        panel.isOpaque = true
        panel.onMouseDown = { [weak self] in self?.onMouseDown() }
        let content = NSView(frame: CGRect(origin: .zero, size: panel.contentLayoutRect.size))
        for view in [canvas, shield] {
            view.frame = content.bounds
            view.autoresizingMask = [.width, .height]
            content.addSubview(view)
        }
        panel.contentView = content
        panel.initialFirstResponder = canvas
        self.panel = panel
        self.style = style
        updateLook()
        setDrawing(true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)
    }

    func hide() {
        controller.endDrawing()
        closePanel()
        style = nil
    }

    private func closePanel() {
        guard let panel else { return }
        if style == .window, savesFrame { settings.whiteboardWindowFrame = panel.frame }
        panel.delegate = nil
        panel.acceptsKey = false
        panel.contentView = nil
        panel.close()
        self.panel = nil
    }

    /// Full screen: whether the board takes clicks as drawing or ignores them. A window can always be drawn on.
    func setDrawing(_ isDrawing: Bool) {
        shield.isHidden = isDrawing || !isFullScreen
        panel?.acceptsKey = isDrawing || !isFullScreen
        if !shield.isHidden { controller.endDrawing() }
        guard let panel else { return }
        panel.invalidateCursorRects(for: shield)
    }

    /// A window lies above the overlay while drawing, or the overlay would take its clicks.
    func setWindowLevel(isDrawing: Bool) {
        if style == .window { panel?.level = isDrawing ? .whiteboard : .floating }
    }

    /// The display of a full-screen board was changed or unplugged.
    func displaysChanged(to displays: [Display]) {
        guard case .fullScreen(let id) = style, let main = displays.first else { return }
        let display = displays.first { $0.id == id } ?? main
        if display.id != id { style = .fullScreen(displayID: display.id) }
        panel?.setFrame(display.frame, display: true)
    }

    private func makeCanvas() -> CanvasLayerView {
        let document = store.load()
        self.document = document
        controller.switchDocument(to: document.currentPage)
        let canvas = CanvasLayerView(controller: controller, background: document.background)
        canvas.onAction = { [weak self] action in
            switch action {
            case .nextPage: self?.goToNextPage()
            case .previousPage: self?.goToPreviousPage()
            case .exit: self?.onExit()
            default: break
            }
        }
        self.canvas = canvas
        observeChanges(of: self) { $0.updateLook() }
        return canvas
    }

    private func updateLook() {
        guard let document, let canvas else { return }
        let background = BoardBackground(settings)
        if document.background != background { document.background = background }
        if canvas.background != background { canvas.background = background }
        guard let panel else { return }
        panel.backgroundColor = NSColor(cgColor: background.color.cgColor)
        if style == .window {
            panel.appearance = NSAppearance(named: background.isDark ? .darkAqua : .aqua)
            panel.title = "Whiteboard – Page \(document.currentPageIndex + 1) of \(document.pages.count)"
        }
    }

    /// The saved frame if enough of it is on a connected display to grab it; otherwise the middle of `display`.
    static func windowFrame(saved: CGRect?, on display: Display, all displays: [Display]) -> CGRect {
        if let saved, saved.width >= 360, saved.height >= 240 {
            let titleBar = CGRect(x: saved.minX, y: saved.maxY - 28, width: saved.width, height: 28)
            let isReachable = displays.contains {
                let visible = $0.frame.intersection(titleBar)
                return !visible.isNull && visible.width >= 100 && visible.height >= 20
            }
            if isReachable { return saved }
        }
        let size = CGSize(
            width: min(960, display.frame.width * 0.8),
            height: min(640, display.frame.height * 0.8)
        )
        let origin = CGPoint(x: display.frame.midX - size.width / 2, y: display.frame.midY - size.height / 2)
        return CGRect(origin: origin, size: size).integral
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onClose()
        return false
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidEndLiveResize(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        if style == .window, savesFrame, let panel { settings.whiteboardWindowFrame = panel.frame }
    }
}

/// Takes clicks and does nothing with them.
private final class ShieldView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}
