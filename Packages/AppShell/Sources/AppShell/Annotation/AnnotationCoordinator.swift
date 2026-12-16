import AnnotationKit
import AnnotationRender
import AppKit
import Observation
import PlatformKit

/// Overlay windows, drawing tools and whiteboard.
@MainActor
@Observable
final class AnnotationCoordinator: FeatureCoordinator {
    /// The drawings of one display. Never removed, so they come back when the display does.
    @MainActor
    final class Surface {
        let controller = ToolController(document: CanvasDocument())
        /// Nil until the overlay is first needed, and while the display is not connected.
        fileprivate(set) var panel: CanvasPanel?
    }

    let whiteboard: WhiteboardController
    /// The canvas used last, which undo, redo and clear apply to.
    private(set) var activeController: ToolController?
    /// What the shapes button draws.
    private(set) var lastShape = Tool.rect

    @ObservationIgnored private(set) var surfaces: [String: Surface] = [:]
    @ObservationIgnored private var displays: [Display] = []
    // Its own share of what it needs, because windows and unfinished work can outlive the services.
    @ObservationIgnored let configuration: LaunchConfiguration
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let state: AppState
    @ObservationIgnored let hotkeys: HotkeyManager
    @ObservationIgnored let recordedWindows: RecordedWindows
    @ObservationIgnored private let store: WhiteboardStore
    @ObservationIgnored private let sync: ToolSync
    @ObservationIgnored private let colorPicker: CustomColorPicker
    /// The mode to return to when a full-screen board closes.
    @ObservationIgnored private var modeBeforeBoard: AnnotationMode?
    /// While recording, what viewers see. The whiteboard opens there.
    @ObservationIgnored private(set) var recordedArea: RecordedArea?
    /// The last time `clear()` emptied other displays than the active one.
    private var clearedDisplays: ClearedDisplays?

    init(services: AppServices) {
        configuration = services.configuration
        settings = services.settings
        state = services.state
        hotkeys = services.hotkeys
        recordedWindows = services.recordedWindows
        store = WhiteboardStore(folder: services.configuration.applicationSupportFolder)
        whiteboard = WhiteboardController(settings: services.settings, store: store)
        sync = ToolSync(settings: services.settings)
        colorPicker = CustomColorPicker()
    }

    var mode: AnnotationMode { state.annotationMode }
    var tool: Tool { settings.value(\.currentTool, default: .pen) }

    func start() {
        sync.add(whiteboard.controller)
        whiteboard.onMouseDown = { [weak self] in self.map { $0.activate($0.whiteboard.controller) } }
        whiteboard.onExit = { [weak self] in
            // In a window there may be no draw mode to leave, and the drawings on the screen should stay.
            if let self, mode == .draw || whiteboard.isFullScreen { setMode(.idle) }
        }
        whiteboard.onClose = { [weak self] in self?.hideWhiteboard() }
        displaysChanged(to: Display.connected)
        sync.start()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidHide),
            name: NSApplication.didHideNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidUnhide),
            name: NSApplication.didUnhideNotification,
            object: nil
        )
        // Whoever changes the mode, the windows follow.
        observeChanges(of: self) {
            _ = $0.mode
        } then: {
            $0.applyMode()
        }
        observeChanges(of: self) { if $0.tool.isShape { $0.lastShape = $0.tool } }
        hotkeys.setHandler(for: .toggleDraw) { [weak self] in self?.toggleDrawPointer() }
        hotkeys.setHandler(for: .toggleWhiteboard) { [weak self] in self?.toggleWhiteboard() }
        hotkeys.setHandler(for: .clearDrawings) { [weak self] in self?.clear() }
    }

    func prepareToQuit() async -> Bool {
        whiteboard.controller.commitText()
        // Another feature may ask something before the app quits.
        uncoverWindows()
        await store.finish()
        return true
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        for surface in surfaces.values { surface.panel?.close() }
        whiteboard.hide()
        colorPicker.close()
    }

    // MARK: Modes

    func toggleDrawPointer() { setMode(mode == .draw ? .pointer : .draw) }

    func setMode(_ mode: AnnotationMode) {
        if mode == .draw { unhideApp() }
        state.setAnnotationMode(mode)
        applyMode()
    }

    /// Makes room for a dialog or an ordinary window: ends draw mode, in which the overlay catches every click, and
    /// hides a full-screen whiteboard, which would cover the window. Drawings and board pages are kept.
    func uncoverWindows() {
        if whiteboard.isFullScreen {
            if modeBeforeBoard == .draw { modeBeforeBoard = .pointer }
            hideWhiteboard()
        }
        if mode == .draw { setMode(.pointer) }
    }

    /// Takes drawings and whiteboard off the screen, for looking at a finished recording. Drawing again, or showing
    /// them, brings them back.
    func putAway() {
        if whiteboard.isVisible { hideWhiteboard() }
        setMode(.idle)
    }

    /// Hiding the app takes the overlay away, so this is no longer draw mode, and the next shortcut starts it again.
    @objc private func appDidHide() {
        if mode == .draw { setMode(.pointer) }
    }

    @objc private func appDidUnhide() { applyMode() }

    private func unhideApp() {
        if NSApplication.shared.isHidden { NSApplication.shared.unhideWithoutActivation() }
    }

    /// ⌘Q while drawing is meant for the app being taught, which does not have the keyboard then. It only ends drawing,
    /// so that the next one gets there.
    func leaveDrawMode() -> Bool {
        guard mode == .draw else { return false }
        uncoverWindows()
        return true
    }

    /// Brings every window in line with the mode.
    private func applyMode() {
        let mode = mode
        if mode == .idle, whiteboard.isFullScreen {
            whiteboard.hide()
            modeBeforeBoard = nil
            activateDisplay()
        }
        whiteboard.setDrawing(mode == .draw)
        whiteboard.setWindowLevel(isDrawing: mode == .draw)

        // All first: when a key window goes away, AppKit offers the keyboard to the next one that takes it.
        let isShown = { (id: String) in mode != .idle && !self.isCoveredByBoard(id) }
        for (id, surface) in surfaces { surface.panel?.acceptsKey = mode == .draw && isShown(id) }
        for display in displays {
            guard let surface = surfaces[display.id] else { continue }
            if mode != .draw || !isShown(display.id) { surface.controller.endDrawing() }
            if isShown(display.id) {
                let panel = surface.panel ?? makePanel(for: surface, on: display)
                panel.acceptsKey = mode == .draw
                // Set in both cases: left unset, macOS lets clicks on transparent pixels through.
                panel.ignoresMouseEvents = mode == .pointer
                // It would show up although the app is hidden. When that ends, this runs again.
                if !NSApplication.shared.isHidden { panel.orderFrontRegardless() }
            } else {
                surface.panel?.orderOut(nil)
            }
        }
        if mode == .draw { takeKeyboard() } else { releaseKeyboard() }
    }

    private func isCoveredByBoard(_ displayID: String) -> Bool { whiteboard.style == .fullScreen(displayID: displayID) }

    private var canvasPanels: [CanvasPanel] {
        surfaces.values.compactMap(\.panel) + [whiteboard.panel].compactMap(\.self)
    }

    private func takeKeyboard() {
        guard !canvasPanels.contains(where: { $0.isKeyWindow && $0.acceptsKey }) else { return }
        let overlay = Display.underPointer.flatMap { surfaces[$0.id]?.panel }
        let target = whiteboard.isFullScreen ? whiteboard.panel : overlay
        target?.makeKey()
    }

    /// Gives the keyboard back to the app in front. A window only does so when it goes away, so a tiny one takes the
    /// keyboard from the overlay, which stays visible, and disappears.
    private func releaseKeyboard() {
        guard canvasPanels.contains(where: { $0.isKeyWindow && !$0.acceptsKey }) else { return }
        let stand = CanvasPanel(covering: CGRect(x: 0, y: 0, width: 1, height: 1), level: .normal)
        stand.ignoresMouseEvents = true
        stand.makeKeyAndOrderFront(nil)
        stand.close()
    }

    // MARK: Displays

    @objc private func screenParametersChanged() { displaysChanged(to: Display.connected) }

    /// Displays were connected, disconnected, moved or changed resolution.
    func displaysChanged(to displays: [Display]) {
        self.displays = displays
        for (id, surface) in surfaces where !displays.contains(where: { $0.id == id }) {
            surface.controller.endDrawing()
            surface.panel?.close()
            surface.panel = nil
        }
        for display in displays {
            if let surface = surfaces[display.id] {
                surface.panel?.setFrame(display.frame, display: true)
            } else {
                let surface = Surface()
                surfaces[display.id] = surface
                sync.add(surface.controller)
            }
        }
        whiteboard.displaysChanged(to: displays)
        if !whiteboard.isVisible, !displays.contains(where: { surfaces[$0.id]?.controller === activeController }) {
            activateDisplay()
        }
        applyMode()
    }

    private func makePanel(for surface: Surface, on display: Display) -> CanvasPanel {
        let panel = CanvasPanel(covering: display.frame, level: .drawingOverlay)
        panel.title = "Drawing overlay"
        panel.onMouseDown = { [weak self, weak surface] in if let surface { self?.activate(surface.controller) } }
        panel.onUndo = { [weak self] in self?.stepClearedDisplays(isRedo: $0) ?? false }
        panel.onQuit = { [weak self] in self?.leaveDrawMode() ?? false }
        let canvas = CanvasLayerView(controller: surface.controller)
        canvas.onAction = { [weak self] action in if action == .exit { self?.setMode(.idle) } }
        panel.contentView = canvas
        panel.makeFirstResponder(canvas)
        surface.panel = panel
        recordedWindows.add(panel)
        return panel
    }

    // MARK: Active canvas

    /// Only one canvas at a time has a selection or text being typed, so colors and undo have one clear target.
    private func activate(_ controller: ToolController) {
        guard controller !== activeController else { return }
        activeController?.endDrawing()
        activeController = controller
    }

    private func activateDisplay() {
        if let id = Display.underPointer?.id ?? displays.first?.id, let surface = surfaces[id] ?? surfaces.values.first
        {
            activate(surface.controller)
        }
    }

    var canUndo: Bool {
        canStepClearedDisplays(isRedo: false)
            || activeController.map { $0.document.canUndo || $0.textSession != nil } ?? false
    }
    var canRedo: Bool { canStepClearedDisplays(isRedo: true) || activeController?.document.canRedo ?? false }
    /// Whether there is anything on any visible kind of canvas.
    var canClear: Bool {
        let controllers = whiteboard.isVisible ? [whiteboard.controller] : surfaces.values.map(\.controller)
        return controllers.contains { !$0.document.canvas.figures.isEmpty || $0.textSession != nil }
    }
    func undo() { if !stepClearedDisplays(isRedo: false) { activeController?.undo() } }
    func redo() { if !stepClearedDisplays(isRedo: true) { activeController?.redo() } }

    /// Clears the canvas used last. If that is a display without drawings, clears the other displays, since the teacher
    /// sees drawings and wants them gone.
    func clear() {
        guard let activeController else { return }
        let isEmpty = activeController.document.canvas.figures.isEmpty && activeController.textSession == nil
        activeController.clear()
        guard isEmpty, !whiteboard.isVisible else { return }
        let before = revisions
        for surface in surfaces.values { surface.controller.clear() }
        let after = revisions
        let cleared = surfaces.filter { before[$0.key] != after[$0.key] }.map(\.value.controller)
        if !cleared.isEmpty { clearedDisplays = ClearedDisplays(controllers: cleared, revisions: after) }
    }

    /// Canvases emptied by one `clear()`. One undo brings all of them back, as long as no display was drawn on since.
    private struct ClearedDisplays {
        var controllers: [ToolController]
        /// Of every display, after the clearing or its latest undo or redo.
        var revisions: [String: Int]
        var isUndone = false
    }

    private var revisions: [String: Int] { surfaces.mapValues { $0.controller.document.revision } }

    private func canStepClearedDisplays(isRedo: Bool) -> Bool {
        guard let clearedDisplays, let activeController, activeController !== whiteboard.controller else {
            return false
        }
        return clearedDisplays.isUndone == isRedo && activeController.textSession == nil
            && clearedDisplays.revisions == revisions
    }

    /// Undoes or redoes the clearing of several displays. False if that was not the last thing that happened.
    private func stepClearedDisplays(isRedo: Bool) -> Bool {
        guard canStepClearedDisplays(isRedo: isRedo), let controllers = clearedDisplays?.controllers else {
            return false
        }
        for controller in controllers { if isRedo { controller.redo() } else { controller.undo() } }
        clearedDisplays?.revisions = revisions
        clearedDisplays?.isUndone = !isRedo
        return true
    }

    // MARK: Tools

    /// Picks a tool to draw with right away. A whiteboard window can be drawn on in every mode, so then the mode stays.
    func pick(_ tool: Tool) {
        settings.currentTool = tool.rawValue
        sync.sync()
        let drawsOnWindow = whiteboard.style == .window && activeController === whiteboard.controller
        if mode != .draw, !drawsOnWindow { setMode(.draw) }
    }

    /// Also recolors the selection or the text being typed.
    func pick(_ color: ColorSelection) {
        settings.colorSelection = color
        sync.sync()
        activeController?.setColor(InkColor(settings.currentColor))
    }

    func pickCustomColor(_ color: SettingsColor) {
        settings.customColor = color
        pick(.custom)
    }

    func showColorPicker() {
        colorPicker.show(settings.customColor) { [weak self] in self?.pickCustomColor($0) }
    }

    func pickWidth(_ index: Int) {
        settings.widthIndex = index
        sync.sync()
        activeController?.setWidth(WidthPreset.allCases[settings.widthIndex])
    }

    // MARK: Whiteboard

    func toggleWhiteboard() {
        if whiteboard.isVisible { hideWhiteboard() } else { showWhiteboard() }
    }

    /// Viewers would not see a whiteboard on another display. One that is open moves to the recorded area.
    func setRecordedArea(_ area: RecordedArea?) {
        let moves = area?.displayUUID != recordedArea?.displayUUID
        recordedArea = area
        whiteboard.savesFrame = area == nil
        guard moves, let area, whiteboard.isVisible, !whiteboard.isOn(area) else { return }
        let mode = mode
        showWhiteboard()
        // Moving it must not start draw mode.
        if mode != self.mode { setMode(mode) }
    }

    /// The area as if it were a display, so that a board in a window opens in the middle of it.
    private var boardDisplay: Display? {
        recordedArea.map { Display(id: $0.displayUUID, frame: $0.visibleFrame) } ?? Display.underPointer
    }

    private func showWhiteboard() {
        guard let display = boardDisplay else { return }
        unhideApp()
        let isWindowed = settings.whiteboardIsWindowed
        whiteboard.show(
            isWindowed ? .window : .fullScreen(displayID: display.id),
            on: isWindowed ? display : displays.first { $0.id == display.id } ?? display,
            staysInside: recordedArea != nil
        )
        if let panel = whiteboard.panel {
            recordedWindows.add(panel)
            panel.onQuit = { [weak self] in self?.leaveDrawMode() ?? false }
        }
        activate(whiteboard.controller)
        if isWindowed {
            applyMode()
        } else {
            modeBeforeBoard = modeBeforeBoard ?? mode
            setMode(.draw)
        }
    }

    private func hideWhiteboard() {
        let restoredMode = whiteboard.isFullScreen ? modeBeforeBoard : nil
        modeBeforeBoard = nil
        whiteboard.hide()
        activateDisplay()
        setMode(restoredMode ?? mode)
    }

    /// Changes how the board opens, and changes it at once if it is open.
    func setWhiteboardWindowed(_ isWindowed: Bool) {
        settings.whiteboardIsWindowed = isWindowed
        guard whiteboard.isVisible, whiteboard.isFullScreen == isWindowed else { return }
        if isWindowed, let mode = modeBeforeBoard { state.setAnnotationMode(mode) }
        modeBeforeBoard = nil
        showWhiteboard()
    }
}
