import AnnotationKit
import AppKit
import Testing

@testable import AnnotationRender

/// Uses a window that is never shown.
@MainActor @Suite(.serialized) struct CanvasLayerViewTests {
    let document = CanvasDocument()
    let controller: ToolController
    let view: CanvasLayerView
    let window: NSWindow

    init() {
        controller = ToolController(document: document)
        view = CanvasLayerView(controller: controller)
        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
    }

    /// `location` is in canvas coordinates, from the top left.
    private func mouse(_ type: NSEvent.EventType, _ location: CGPoint, flags: NSEvent.ModifierFlags = []) throws
        -> NSEvent
    {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: view.convert(location, to: nil),
                modifierFlags: flags,
                timestamp: CACurrentMediaTime(),
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 0.5
            )
        )
    }

    private func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    @Test func mouseDrawsWithFullPressureInTopLeftCoordinates() throws {
        view.mouseDown(with: try mouse(.leftMouseDown, point(10, 20)))
        view.mouseDragged(with: try mouse(.leftMouseDragged, point(60, 20)))
        view.mouseUp(with: try mouse(.leftMouseUp, point(90, 20)))
        let stroke = try #require(document.canvas.figures.first)
        #expect(stroke.points.first?.location == point(10, 20))
        #expect(stroke.points.last?.location == point(90, 20))
        #expect(stroke.points.allSatisfy { $0.pressure == 1 })
    }

    @Test func keysReachTheControllerOrTheApp() throws {
        var actions: [DrawModeAction] = []
        view.onAction = { actions.append($0) }
        window.makeFirstResponder(view)
        view.keyDown(with: try key("h"))
        #expect(controller.tool == .highlighter)
        view.keyDown(with: try key("\u{1B}", code: 53))
        let arrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        view.keyDown(with: try key(arrow, code: 124, flags: [.function, .numericPad]))
        #expect(actions == [.exit, .nextPage])

        document.perform(AddFigures([makeFigure(.line, [.zero, point(9, 9)])]))
        #expect(view.performKeyEquivalent(with: try key("z", flags: .command)))
        #expect(document.canvas.figures.isEmpty)
        #expect(view.performKeyEquivalent(with: try key("z", flags: [.command, .shift])))
        #expect(document.canvas.figures.count == 1)
    }

    @Test func changesFromOutsideLeadToOneFrame() async throws {
        view.submitFrame()
        let count = view.submittedFrameCount
        document.perform(AddFigures([makeFigure(.line, [.zero, point(9, 9)])]))
        document.undo()
        view.background = BoardBackground()
        for _ in 0..<5 { await Task.yield() }
        #expect(view.submittedFrameCount == count + 1)
        document.redo()
        for _ in 0..<5 { await Task.yield() }
        #expect(view.submittedFrameCount == count + 2)
        for _ in 0..<5 { await Task.yield() }
        #expect(view.submittedFrameCount == count + 2)
    }

    @Test func closedViewsAreReleased() async {
        weak var released: CanvasLayerView?
        do {
            let canvas = CanvasLayerView(controller: controller)
            released = canvas
            window.contentView = canvas
            canvas.submitFrame()
            window.contentView = nil
        }
        // The display link and pending main actor work let go of the view a little later.
        for _ in 0..<100 where released != nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(released == nil)
    }

    // MARK: Text

    private func startTyping(at location: CGPoint = point(50, 50)) throws -> CanvasTextEditor {
        controller.tool = .text
        view.mouseDown(with: try mouse(.leftMouseDown, location))
        view.mouseUp(with: try mouse(.leftMouseUp, location))
        let editor = try #require(view.textEditor)
        #expect(window.firstResponder === editor)
        return editor
    }

    @Test func typingMakesATextFigure() throws {
        let editor = try startTyping()
        editor.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(document.canvas.figures.isEmpty)
        editor.keyDown(with: try key("\u{1B}", code: 53))
        view.submitFrame()
        #expect(document.canvas.figures.map(\.text) == ["Hello"])
        #expect(view.textEditor == nil)
        #expect(view.subviews.isEmpty)
        #expect(window.firstResponder === view)
    }

    @Test func clickingJustOutsideTheEditorKeepsTheFocus() throws {
        let editor = try startTyping()
        let anywhere = NSRange(location: NSNotFound, length: 0)
        editor.insertText("Hello", replacementRange: anywhere)
        // Close enough to hit the text again, but outside the editor.
        let beside = point(editor.frame.minX - 3, editor.frame.midY)
        view.mouseDown(with: try mouse(.leftMouseDown, beside))
        view.mouseUp(with: try mouse(.leftMouseUp, beside))
        #expect(view.textEditor === editor)
        #expect(window.firstResponder === editor)
        editor.insertText("!", replacementRange: anywhere)
        controller.commitText()
        #expect(document.canvas.figures.map(\.text) == ["Hello!"])
        #expect(controller.tool == .text)
    }

    @Test func inputMethodTextIsComposedAndKept() throws {
        let editor = try startTyping()
        let anywhere = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: anywhere)
        #expect(editor.hasMarkedText())
        #expect(controller.textSession?.figure.text == "ni")
        editor.insertText("你", replacementRange: anywhere)
        #expect(!editor.hasMarkedText())
        #expect(controller.textSession?.figure.text == "你")
        // The candidate window of an input method asks for this.
        #expect(editor.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil).height > 0)
    }

    @Test func undoWhileTypingStaysInTheEditor() throws {
        let editor = try startTyping()
        editor.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.performKeyEquivalent(with: try key("z", flags: .command)))
        #expect(editor.string.isEmpty)
        #expect(controller.textSession != nil)
    }

    @Test func styleChangesReachTheEditor() throws {
        let editor = try startTyping()
        editor.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        let width = editor.frame.width
        controller.setWidth(.extraThick)
        controller.setColor(.blue)
        view.submitFrame()
        #expect(editor.frame.width > width * 1.5)
        #expect(editor.font?.pointSize == 68)
        #expect(editor.style?.color == .blue)
    }

    @Test(arguments: ["Highly", "Two\nlines", "你好 gj"])
    func textDoesNotJumpWhenTypingEnds(text: String) throws {
        let editor = try startTyping()
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        let session = try #require(controller.textSession)
        // The editor and the figure, both drawn into an image of the editor's size at scale 1.
        let size = editor.bounds.size
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(size.width.rounded(.up)),
                pixelsHigh: Int(size.height.rounded(.up)),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        editor.cacheDisplay(in: editor.bounds, to: bitmap)
        var figure = session.figure
        figure.points[0].location = .zero
        let viewport = CanvasViewport(size: CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh), scale: 1)
        let image = CoreGraphicsCanvasRenderer().image(of: CanvasScene(figures: [figure]), viewport: viewport, at: 0)
        let drawn = Pixels(try #require(image)).inkBox
        let typed = Pixels(try #require(bitmap.cgImage)).inkBox
        #expect(!drawn.isNull)
        #expect(abs(drawn.minX - typed.minX) <= 1 && abs(drawn.maxX - typed.maxX) <= 1, "\(drawn) \(typed)")
        #expect(abs(drawn.minY - typed.minY) <= 1 && abs(drawn.maxY - typed.maxY) <= 1, "\(drawn) \(typed)")
    }
}
