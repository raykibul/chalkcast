import AnnotationKit
import AnnotationRender
import AppKit
import PlatformKit

extension AnnotationCoordinator {
    func selfTest(_ test: SelfTest) async throws {
        // Launching may still bring the app to the front.
        try await Task.sleep(for: .seconds(1))
        NSApp.deactivate()
        await test.check("another app is in front") { !isInFront && !NSApp.isActive }
        test.check("no overlay before drawing", surfaces.values.allSatisfy { $0.panel == nil })
        services.hotkeys.trigger(.toggleDraw)
        guard let (panel, controller) = keyOverlay else {
            test.check("an overlay takes the keyboard", false)
            return
        }
        test.check("an overlay takes the keyboard", true)
        test.check("the other app stays in front", !isInFront)
        test.check(
            "one overlay per display",
            surfaces.values.count { $0.panel?.isVisible == true } == NSScreen.screens.count
        )
        test.check("the overlay covers its display", panel.frame == panel.screen?.frame)
        test.check("the overlay catches the mouse", !panel.ignoresMouseEvents)

        await drawWithEveryTool(test, panel, controller)
        await testModes(test, panel, controller)
        testDisplays(test, controller)
        await testWhiteboard(test)
        setMode(.idle)
        for surface in surfaces.values { surface.controller.clear() }
    }

    /// `NSApp.isActive` says something else: whether a window of ours has the keyboard.
    private var isInFront: Bool { NSWorkspace.shared.frontmostApplication == .current }

    private var keyOverlay: (CanvasPanel, ToolController)? {
        surfaces.values.lazy.compactMap { surface in surface.panel.map { ($0, surface.controller) } }
            .first { $0.0.isKeyWindow }
    }

    private func save(
        _ controller: ToolController,
        _ size: CGSize,
        _ test: SelfTest,
        as name: String,
        board: Bool = false
    ) {
        let scene = CanvasScene(controller: controller, background: board ? whiteboard.document?.background : nil)
        let image = CoreGraphicsCanvasRenderer().image(
            of: scene,
            viewport: CanvasViewport(size: size, scale: 1),
            at: ProcessInfo.processInfo.systemUptime
        )
        test.save(image, as: name)
    }

    private func wave(from start: CGPoint, length: CGFloat) -> [CGPoint] {
        (0...30).map { CGPoint(x: start.x + length * CGFloat($0) / 30, y: start.y + 30 * sin(CGFloat($0) / 4)) }
    }

    // MARK: Tools

    private func drawWithEveryTool(_ test: SelfTest, _ panel: CanvasPanel, _ controller: ToolController) async {
        let settings = services.settings
        let top = panel.frame.height - 200
        var figures: [Figure] { controller.document.canvas.figures }

        test.key("p", in: panel)
        await test.drag(wave(from: CGPoint(x: 100, y: top), length: 250), in: panel)
        test.key("h", in: panel)
        test.key("2", in: panel)
        await test.drag(wave(from: CGPoint(x: 400, y: top), length: 250), in: panel)
        test.check("pen and highlighter draw", figures.map(\.kind) == [.stroke, .highlighter])
        test.check("keys pick colors", figures.last?.style.color == InkColor(settings.palette[1]))
        await test.check("keys change the settings") {
            settings.currentTool == "highlighter" && settings.colorSelection == .palette(1)
        }
        test.check("every display has the same tool", surfaces.values.allSatisfy { $0.controller.tool == .highlighter })

        for (index, shape) in Tool.shapes.enumerated() {
            pick(shape)
            pick(.palette(index % 4))
            let start = CGPoint(x: 100 + 160 * CGFloat(index), y: top - 100)
            await test.drag([start, CGPoint(x: start.x + 120, y: start.y - 80)], in: panel)
        }
        test.check("every shape draws", figures.suffix(5).map(\.kind) == [.line, .arrow, .rect, .ellipse, .diamond])
        test.key("s", in: panel)
        test.check("S goes on to the next shape", controller.tool == .line)

        test.key("t", in: panel)
        let textPoint = CGPoint(x: 700, y: top)
        test.mouse(.leftMouseDown, at: textPoint, in: panel)
        test.mouse(.leftMouseUp, at: textPoint, in: panel)
        await test.check("a click starts a text") { panel.firstResponder is NSTextView }
        for letter in "Photosynthesis" { test.key(String(letter), in: panel) }
        test.key("\u{1b}", code: 53, in: panel)
        test.check("typed text stays", figures.last?.text == "Photosynthesis", figures.last?.text ?? "none")
        test.check("Esc after typing keeps drawing", mode == .draw)
        await test.check("the canvas has the keyboard again") { !(panel.firstResponder is NSTextView) }

        settings.fadePenDuration = 0.5
        settings.laserDuration = 0.4
        let count = figures.count
        pick(Tool.fadePen)
        test.check("settings reach the tools at once", controller.fadePenLifetime == 0.5)
        await test.drag(wave(from: CGPoint(x: 100, y: top - 300), length: 250), in: panel)
        test.key("l", in: panel)
        await test.drag(wave(from: CGPoint(x: 400, y: top - 300), length: 250), in: panel)
        test.check("fade pen and laser show", controller.liveContent.transients.count == 2)
        save(controller, panel.frame.size, test, as: "tools")
        await test.screenshot(as: "screen-draw", of: panel.screen)
        await test.check("fade pen and laser disappear") { controller.liveContent.transients.isEmpty }
        test.check("they leave nothing behind", figures.count == count)

        test.key("e", in: panel)
        await test.drag([CGPoint(x: 90, y: top + 60), CGPoint(x: 110, y: top - 60)], in: panel)
        test.check(
            "the eraser removes the pen stroke",
            figures.count == count - 1 && figures.first?.kind == .highlighter
        )
        test.key("z", modifiers: .command, in: panel)
        test.check("⌘Z brings it back", figures.count == count && figures.first?.kind == .stroke)
        test.key("z", modifiers: [.command, .shift], in: panel)
        test.check("⇧⌘Z removes it again", figures.count == count - 1)
        undo()
        test.check("the undo button does the same", figures.count == count && canRedo)

        pick(Tool.select)
        let rectangle = figures.first { $0.kind == .rect }
        let edge = CGPoint(x: 100 + 160 * 2, y: top - 140)
        await test.drag([edge, CGPoint(x: edge.x + 40, y: edge.y - 120)], in: panel)
        let moved = figures.first { $0.id == rectangle?.id }
        test.check("select moves a figure", moved?.transform.tx == 40 && moved?.transform.ty == 120)
        pickWidth(3)
        test.check(
            "a new width restyles the selection",
            figures.first { $0.id == rectangle?.id }?.style.width == settings.widthPresets[3]
        )
        save(controller, panel.frame.size, test, as: "selected")
        pickWidth(1)
    }

    // MARK: Modes

    private func testModes(_ test: SelfTest, _ panel: CanvasPanel, _ controller: ToolController) async {
        let drawings = controller.document.canvas
        services.hotkeys.trigger(.toggleDraw)
        test.check("pointer mode keeps the drawings on screen", mode == .pointer && panel.isVisible)
        test.check("pointer mode lets clicks through", panel.ignoresMouseEvents)
        await test.check("pointer mode gives the keyboard back") { NSApp.keyWindow == nil && !NSApp.isActive }
        await test.screenshot(as: "screen-pointer", of: panel.screen)

        services.hotkeys.trigger(.toggleDraw)
        await test.check("drawing takes the keyboard again") { keyOverlay != nil }
        keyOverlay.map { test.key("\u{1b}", code: 53, in: $0.0) }
        test.check("Esc hides the overlay", mode == .idle && !panel.isVisible)
        await test.check("no window keeps the keyboard") { NSApp.keyWindow == nil && !NSApp.isActive }
        test.check("the drawings are kept", controller.document.canvas == drawings)

        services.hotkeys.trigger(.clearDrawings)
        test.check("the clear shortcut clears", controller.document.canvas.figures.isEmpty)
        undo()
        test.check("clearing can be undone", controller.document.canvas == drawings)

        setMode(.draw)
        NSApp.hide(nil)
        await test.check("hiding the app ends draw mode") { NSApp.isHidden && mode == .pointer }
        await test.check("and takes the overlay away") { !panel.isVisible }
        services.hotkeys.trigger(.toggleDraw)
        await test.check("the next shortcut draws again") { mode == .draw && !NSApp.isHidden && panel.isVisible }
        await test.check("with the keyboard") { keyOverlay != nil }

        testClearingAnotherDisplay(test)
        setMode(.idle)
        services.state.setAnnotationMode(.pointer)
        await test.check("the windows follow the app state") { panel.isVisible }
    }

    private func testClearingAnotherDisplay(_ test: SelfTest) {
        let connected = Display.connected
        let other = Display(id: "other", frame: CGRect(x: 40, y: 40, width: 400, height: 300))
        displaysChanged(to: connected + [other])
        defer { displaysChanged(to: connected) }
        guard let (panel, controller) = keyOverlay, let drawn = surfaces["other"]?.controller else { return }
        controller.clear()
        drawn.document.perform(
            AddFigures([
                Figure(
                    kind: .line,
                    style: .init(color: .red, width: 4),
                    points: [.zero].map { StrokePoint(location: $0) }
                )
            ])
        )
        let drawing = drawn.document.canvas
        clear()
        test.check("clear reaches a display that was not drawn on last", drawn.document.canvas.figures.isEmpty)
        test.key("z", modifiers: .command, in: panel)
        test.check("⌘Z brings that display back", drawn.document.canvas == drawing)
        test.check("and leaves the one with the keyboard alone", controller.document.canvas.figures.isEmpty)
        test.key("z", modifiers: [.command, .shift], in: panel)
        test.check("⇧⌘Z clears it again", drawn.document.canvas.figures.isEmpty)
        test.key("z", modifiers: .command, in: panel)
        drawn.clear()
        test.key("z", modifiers: .command, in: panel)
        test.check("after another change ⌘Z is for one display", !controller.document.canvas.figures.isEmpty)
    }

    // MARK: Displays

    private func testDisplays(_ test: SelfTest, _ controller: ToolController) {
        let drawings = controller.document.canvas
        guard let id = surfaces.first(where: { $0.value.controller === controller })?.key else { return }
        displaysChanged(to: [Display(id: "another", frame: CGRect(x: 0, y: 0, width: 400, height: 300))])
        test.check("an unplugged display has no overlay", surfaces[id]?.panel == nil)
        displaysChanged(to: Display.connected)
        test.check("its drawings come back with it", surfaces[id]?.controller.document.canvas == drawings)
        test.check("and so does its overlay", surfaces[id]?.panel?.isVisible == true)
    }

    // MARK: Whiteboard

    private func testWhiteboard(_ test: SelfTest) async {
        let settings = services.settings
        services.hotkeys.trigger(.toggleWhiteboard)
        guard let panel = whiteboard.panel, let board = whiteboard.document else {
            test.check("the whiteboard opens", false)
            return
        }
        test.check("the whiteboard fills the screen", panel.isVisible && panel.frame == panel.screen?.frame)
        test.check("it opens ready to draw", mode == .draw && panel.isKeyWindow)
        let size = panel.frame.size
        let middle = size.height / 2

        settings.whiteboardColor = "green"
        settings.whiteboardPattern = "grid"
        await test.check("settings change the board") {
            board.background == BoardBackground(board: .green, pattern: .grid)
        }
        pick(.palette(5))
        test.key("p", in: panel)
        await test.drag(wave(from: CGPoint(x: 200, y: middle), length: 400), in: panel)
        save(whiteboard.controller, size, test, as: "board-page-1", board: true)
        await test.screenshot(as: "screen-board", of: panel.screen)

        test.key("\u{F703}", code: 124, in: panel)
        test.check("→ adds a page", board.pages.count == 2 && board.currentPageIndex == 1)
        pick(Tool.arrow)
        await test.drag([CGPoint(x: 200, y: middle), CGPoint(x: 500, y: middle + 100)], in: panel)
        settings.whiteboardColor = "white"
        settings.whiteboardPattern = "dots"
        pick(.palette(0))
        await test.check("the pattern changes while drawing") { board.background.pattern == .dots }
        test.key("\u{F702}", code: 123, in: panel)
        test.check("← goes back", board.currentPageIndex == 0 && board.currentPage.canvas.figures.count == 1)
        test.key("\u{F703}", code: 124, in: panel)
        test.check("pages keep their drawings", board.currentPage.canvas.figures.first?.kind == .arrow)
        save(whiteboard.controller, size, test, as: "board-page-2", board: true)

        setMode(.pointer)
        await test.drag([CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 300)], in: panel)
        test.check("pointer mode does not draw on the board", board.currentPage.canvas.figures.count == 1)
        uncoverWindows()
        test.check("a full-screen board makes room for windows", !whiteboard.isVisible && !panel.isVisible)
        test.check("the overlay does too", mode == .pointer)
        toggleWhiteboard()
        test.check("the board comes back as it was", mode == .draw && board.currentPage.canvas.figures.count == 1)

        setWhiteboardWindowed(true)
        test.check("the board moves to a window", whiteboard.panel?.styleMask.contains(.titled) == true)
        test.check("the earlier mode is back", mode == .pointer)
        if let window = whiteboard.panel {
            await test.drag([CGPoint(x: 60, y: 60), CGPoint(x: 260, y: 160)], in: window)
            test.check("a window draws in pointer mode too", board.currentPage.canvas.figures.count == 2)
            await test.screenshot(as: "screen-window", of: window.screen)
            test.key("w", modifiers: .command, in: window)
            test.check("⌘W closes it", !whiteboard.isVisible)
        }
        settings.whiteboardIsWindowed = false

        _ = await prepareToQuit()
        let file = services.configuration.applicationSupportFolder.appending(path: "Whiteboard.json")
        let saved = (try? Data(contentsOf: file)).flatMap { try? WhiteboardDocument(jsonData: $0) }
        test.check("both pages are saved", saved?.pages.map(\.canvas) == board.pages.map(\.canvas))
        test.check(
            "the board remembers its look and page",
            saved?.background == board.background && saved?.currentPageIndex == 1
        )
    }
}
