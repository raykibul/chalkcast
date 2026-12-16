import CoreGraphics
import Foundation
import Testing

@testable import AnnotationKit

@MainActor @Suite struct ToolControllerTests {
    let document = CanvasDocument()
    let controller: ToolController

    init() { controller = ToolController(document: document) }

    private var figures: [Figure] { document.canvas.figures }

    private func add(_ figure: Figure) { document.perform(AddFigures([figure])) }

    // MARK: Drawing

    @Test func penStrokeIsLiveUntilReleased() {
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        controller.pointerMoved(PointerInput(location: point(30, 0), timestamp: 0.01))
        #expect(figures.isEmpty)
        #expect(controller.liveContent.figures.count == 1)
        controller.pointerUp(PointerInput(location: point(60, 0), timestamp: 0.02))
        #expect(controller.liveContent.figures.isEmpty)
        #expect(figures.first?.kind == .stroke)
        #expect(figures.first?.points.last?.location == point(60, 0))
        controller.undo()
        #expect(figures.isEmpty)
    }

    @Test func clickWithPenDrawsADot() {
        controller.click(point(5, 5))
        #expect(figures.count == 1)
    }

    @Test func liftingATabletPenDoesNotThinTheEnd() {
        controller.pointerDown(PointerInput(location: .zero, pressure: 0.8, timestamp: 0))
        controller.pointerMoved(PointerInput(location: point(30, 0), pressure: 0.8, timestamp: 0.01))
        controller.pointerUp(PointerInput(location: point(40, 0), pressure: 0, timestamp: 0.02))
        #expect(figures[0].points.allSatisfy { $0.pressure > 0.7 })
    }

    @Test(arguments: [Tool.pen, .highlighter])
    func shiftDrawsAStraightLine(tool: Tool) {
        controller.tool = tool
        controller.drag(point(0, 0), point(40, 70), point(100, 50), modifiers: .shift)
        let points = figures[0].points.map(\.location)
        #expect(points.first == .zero)
        #expect(points.last == point(100, 50))
        #expect(points.allSatisfy { abs($0.y - $0.x / 2) < 0.001 })
    }

    @Test func shiftInTheMiddleOfAStrokeKeepsWhatWasDrawn() {
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        controller.pointerMoved(PointerInput(location: point(0, 50), timestamp: 0.01))
        controller.pointerMoved(PointerInput(location: point(90, 90), timestamp: 0.02, modifiers: .shift))
        controller.pointerMoved(PointerInput(location: point(100, 50), timestamp: 0.03, modifiers: .shift))
        controller.pointerUp(PointerInput(location: point(100, 50), timestamp: 0.04, modifiers: .shift))
        let points = figures[0].points.map(\.location)
        #expect(points.contains(point(0, 50)))
        #expect(!points.contains { $0.y > 50.001 })
    }

    @Test func pressingShiftWithoutMovingUpdatesTheShape() {
        controller.tool = .rect
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        controller.pointerMoved(PointerInput(location: point(100, 40), timestamp: 0.01))
        controller.modifiersChanged(.shift)
        #expect(controller.liveContent.figures[0].points[1].location == point(100, 100))
        controller.modifiersChanged([])
        #expect(controller.liveContent.figures[0].points[1].location == point(100, 40))
    }

    @Test(arguments: [Tool.rect, .ellipse, .diamond])
    func shiftMakesShapesRegular(tool: Tool) {
        controller.tool = tool
        controller.drag(point(100, 100), point(40, 130), modifiers: .shift)
        #expect(figures[0].points[1].location == point(40, 160))
    }

    @Test(arguments: [Tool.line, .arrow])
    func shiftSnapsLinesTo45Degrees(tool: Tool) {
        controller.tool = tool
        controller.drag(point(0, 0), point(100, 8), modifiers: .shift)
        controller.drag(point(0, 0), point(50, 60), modifiers: .shift)
        #expect(abs(figures[0].points[1].location.y) < 0.001)
        let end = figures[1].points[1].location
        #expect(abs(end.x - end.y) < 0.001)
    }

    @Test func clickWithShapeToolDrawsNothing() {
        controller.tool = .rect
        controller.click(point(5, 5))
        #expect(!document.canUndo)
    }

    @Test func cancelledGestureChangesNothing() {
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        #expect(controller.perform(.exit))
        controller.pointerUp(PointerInput(location: point(50, 50), timestamp: 0.1))
        #expect(figures.isEmpty)
        #expect(!controller.perform(.exit))
    }

    @Test func undoDuringAStrokeOnlyDropsThatStroke() {
        controller.drag(point(0, 0), point(50, 0))
        let before = figures
        controller.pointerDown(PointerInput(location: point(0, 50), timestamp: 1))
        controller.pointerMoved(PointerInput(location: point(50, 50), timestamp: 1.1))
        controller.undo()
        #expect(controller.liveContent.figures.isEmpty)
        #expect(figures == before)
        controller.pointerUp(PointerInput(location: point(60, 50), timestamp: 1.2))
        #expect(figures == before)
        controller.undo()
        #expect(figures.isEmpty)
    }

    // MARK: Strokes that disappear

    @Test func laserFadesAndStaysOutOfHistory() {
        controller.tool = .laser
        controller.drag(point(0, 0), point(50, 0), from: 10)
        #expect(!document.canUndo)
        #expect(controller.liveContent.isAnimating(at: 10.1))
        #expect(!controller.liveContent.isAnimating(at: 10.9))
        controller.removeExpiredStrokes(at: 10.9)
        #expect(controller.liveContent.transients.isEmpty)
    }

    @Test func laserTrailDropsOldPoints() {
        controller.tool = .laser
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        for step in 1...1000 {
            controller.pointerMoved(PointerInput(location: point(CGFloat(step), 0), timestamp: Double(step) * 0.01))
        }
        #expect(controller.liveContent.transients[0].figure.points.count <= 81)
    }

    @Test func laserGoesOnAfterAPause() {
        controller.tool = .laser
        controller.pointerDown(PointerInput(location: .zero, timestamp: 0))
        controller.removeExpiredStrokes(at: 5)
        #expect(controller.liveContent.transients.isEmpty)
        controller.pointerMoved(PointerInput(location: point(5, 0), timestamp: 6))
        controller.pointerMoved(PointerInput(location: point(9, 0), timestamp: 6.1))
        #expect(controller.liveContent.transients.map(\.figure.points.count) == [2])
    }

    @Test func fadePenDisappearsAfterItsLifetime() {
        controller.tool = .fadePen
        controller.fadePenLifetime = 3
        controller.drag(point(0, 0), point(50, 0), from: 10)
        #expect(figures.isEmpty && !document.canUndo)
        let stroke = controller.liveContent.transients[0]
        #expect(stroke.opacity(at: 11) == 1)
        #expect(stroke.opacity(at: 12.8) < 1)
        #expect(stroke.isExpired(at: 13.1))
    }

    // MARK: Eraser

    @Test func oneEraserDragIsOneUndoStep() {
        let lines = (0..<3).map { makeFigure(.line, [point(CGFloat($0) * 40, 0), point(CGFloat($0) * 40, 50)]) }
        lines.forEach(add)
        controller.tool = .eraser
        controller.pointerDown(PointerInput(location: point(-20, 25), timestamp: 0))
        controller.pointerMoved(PointerInput(location: point(45, 25), timestamp: 0.1))
        #expect(controller.hiddenFigureIDs == [lines[0].id, lines[1].id])
        #expect(figures.count == 3)
        controller.pointerUp(PointerInput(location: point(45, 25), timestamp: 0.2))
        #expect(figures == [lines[2]])
        #expect(controller.hiddenFigureIDs.isEmpty)
        controller.undo()
        #expect(figures == lines)
    }

    // MARK: Select, move, resize

    @Test func movingIsOneUndoStep() {
        let rect = makeFigure(.rect, [point(0, 0), point(50, 50)])
        add(rect)
        controller.tool = .select
        controller.drag(point(0, 25), point(20, 30), point(100, 35))
        #expect(document.geometry(of: figures[0]).contentBox == CGRect(x: 100, y: 10, width: 50, height: 50))
        #expect(controller.selection.count == 1)
        controller.undo()
        #expect(figures == [rect])
    }

    @Test func clickOnlySelects() {
        add(makeFigure(.rect, [point(0, 0), point(50, 50)]))
        let revision = document.revision
        controller.tool = .select
        controller.click(point(0, 25))
        #expect(controller.selection.count == 1)
        #expect(document.revision == revision)
        controller.click(point(300, 300))
        #expect(controller.selection.isEmpty)
    }

    @Test func shiftClickAndRubberBandSelectSeveral() {
        add(makeFigure(.line, [point(0, 0), point(50, 0)]))
        add(makeFigure(.line, [point(0, 40), point(50, 40)]))
        controller.tool = .select
        controller.click(point(20, 0))
        controller.click(point(20, 40), modifiers: .shift)
        #expect(controller.selection.count == 2)
        controller.click(point(300, 300))
        controller.drag(point(-20, -20), point(60, 60))
        #expect(controller.selection.count == 2)
        controller.deleteSelection()
        #expect(figures.isEmpty)
        controller.undo()
        #expect(figures.count == 2)
    }

    @Test func cornerResizesAndShiftKeepsProportions() {
        add(makeFigure(.rect, [point(0, 0), point(100, 50)]))
        controller.tool = .select
        controller.click(point(50, 0))
        controller.drag(point(100, 50), point(150, 80))
        #expect(document.geometry(of: figures[0]).contentBox == CGRect(x: 0, y: 0, width: 150, height: 80))
        controller.undo()
        controller.drag(point(100, 50), point(200, 60), modifiers: .shift)
        #expect(document.geometry(of: figures[0]).contentBox == CGRect(x: 0, y: 0, width: 200, height: 100))
        controller.undo()
        #expect(document.geometry(of: figures[0]).contentBox == CGRect(x: 0, y: 0, width: 100, height: 50))
    }

    @Test func edgeResizesOneDirection() {
        add(makeFigure(.ellipse, [point(0, 0), point(100, 50)]))
        controller.tool = .select
        controller.click(point(50, 0))
        controller.drag(point(0, 25), point(-30, 70))
        #expect(document.geometry(of: figures[0]).contentBox.integral == CGRect(x: -30, y: 0, width: 130, height: 50))
    }

    @Test func lineEndsCanBeDragged() {
        add(makeFigure(.arrow, [point(0, 0), point(100, 0)]).moved(by: CGVector(dx: 0, dy: 10)))
        controller.tool = .select
        controller.click(point(50, 10))
        controller.drag(point(100, 10), point(80, 90))
        #expect(figures[0].points.map(\.location) == [point(0, 10), point(80, 90)])
    }

    @Test func textResizeScalesTheFont() {
        let text = makeFigure(.text, [point(10, 10)], text: "Hello")
        add(text)
        controller.tool = .select
        controller.click(point(20, 20))
        let box = document.geometry(of: text).contentBox
        controller.drag(point(box.maxX, box.maxY), point(box.maxX + box.width, box.maxY + box.height))
        #expect(abs(figures[0].textPlacement.fontSize - 2 * text.textPlacement.fontSize) < 0.01)
        #expect(figures[0].textPlacement.origin == point(10, 10))
    }

    @Test func strokesHaveNoHandles() {
        add(makeFigure(.stroke, [point(0, 0), point(100, 0)]))
        controller.tool = .select
        controller.click(point(50, 0))
        #expect(controller.liveContent.selection?.frames.count == 1)
        #expect(controller.liveContent.selection?.handles.isEmpty == true)
    }

    @Test func presetWidthsReplaceTheDefaults() {
        controller.presetWidths = [.medium: 6]
        controller.tool = .line
        controller.drag(point(0, 0), point(50, 0))
        controller.tool = .highlighter
        controller.drag(point(0, 0), point(50, 0))
        controller.setWidth(.thin)
        controller.tool = .line
        controller.drag(point(0, 0), point(50, 0))
        #expect(figures.map(\.style.width) == [6, 28, 2])
    }

    @Test func restylingTheSelectionIsUndoable() {
        add(makeFigure(.rect, [point(0, 0), point(50, 50)]))
        controller.tool = .select
        controller.click(point(0, 25))
        controller.selectColor(slot: 1)
        controller.setWidth(.extraThick)
        #expect(figures[0].style.color == .blue)
        #expect(figures[0].style.width == 14)
        controller.undo()
        #expect(figures[0].style.width == 4)
        controller.undo()
        #expect(figures[0].style.color == .red)
    }

    // MARK: Text

    @Test func typingIsOneStep() {
        controller.tool = .text
        controller.click(point(100, 100))
        controller.updateText("Hel")
        controller.updateText("Hello")
        #expect(figures.isEmpty)
        controller.commitText()
        #expect(figures.first?.text == "Hello")
        controller.undo()
        #expect(figures.isEmpty)
    }

    @Test func clickingElsewhereCommitsAndStartsAgain() {
        controller.tool = .text
        controller.click(point(100, 100))
        controller.updateText("A")
        controller.click(point(300, 300))
        #expect(figures.count == 1)
        #expect(controller.textSession != nil)
        controller.tool = .pen
        #expect(figures.count == 1)
        #expect(controller.textSession == nil)
    }

    @Test func editingExistingText() throws {
        let text = makeFigure(.text, [point(10, 10)], text: "Hello")
        add(text)
        controller.tool = .select
        controller.click(point(20, 20), count: 2)
        #expect(controller.hiddenFigureIDs == [text.id])
        controller.updateText("Bye")
        controller.commitText()
        #expect(figures.map(\.text) == ["Bye"])
        controller.undo()
        #expect(figures == [text])

        controller.beginText(at: point(20, 20), timestamp: 0)
        controller.updateText("")
        controller.commitText()
        #expect(figures.isEmpty)
        controller.undo()
        #expect(figures == [text])

        controller.beginText(at: point(20, 20), timestamp: 0)
        controller.updateText("Nope")
        controller.cancelText()
        #expect(figures == [text])
    }

    @Test func fontSizeFollowsTheWidth() throws {
        controller.tool = .text
        controller.click(point(100, 100))
        let before = try #require(controller.textSession).figure.textPlacement.fontSize
        controller.perform(.widerStroke)
        #expect(try #require(controller.textSession).figure.textPlacement.fontSize > before)
    }

    // MARK: Everything else

    @Test func switchingDocumentsCommitsText() {
        controller.tool = .text
        controller.click(point(100, 100))
        controller.updateText("A")
        let other = CanvasDocument()
        controller.switchDocument(to: other)
        #expect(figures.count == 1)
        #expect(other.canvas.figures.isEmpty)
        #expect(controller.document === other)
    }

    @Test func pageKeysCommitTextAndAreLeftToTheCaller() {
        controller.tool = .text
        controller.click(point(100, 100))
        controller.updateText("A")
        #expect(!controller.perform(.nextPage))
        #expect(figures.count == 1)
    }

    @Test func drawModeKeys() {
        func action(_ key: Character, _ modifiers: InputModifiers = []) -> DrawModeAction? {
            DrawModeAction(key: .character(key), modifiers: modifiers)
        }
        #expect(action("p") == .selectTool(.pen))
        #expect(action("H", .shift) == .selectTool(.highlighter))
        #expect(action("6") == .selectColor(5))
        #expect(action("7") == nil)
        #expect(action("z", .command) == .undo)
        #expect(action("Z", [.command, .shift]) == .redo)
        #expect(action("p", .command) == nil)
        #expect(DrawModeAction(key: .escape) == .exit)
        #expect(DrawModeAction(key: .rightArrow) == .nextPage)
    }

    @Test func shapeKeyRemembersAndCycles() {
        controller.perform(.cycleShapes)
        #expect(controller.tool == .rect)
        controller.perform(.cycleShapes)
        #expect(controller.tool == .ellipse)
        controller.tool = .pen
        controller.perform(.cycleShapes)
        #expect(controller.tool == .ellipse)
    }

    @Test func widthStopsAtTheEnds() {
        for _ in 0..<9 { controller.perform(.widerStroke) }
        #expect(controller.width == .extraThick)
        for _ in 0..<9 { controller.perform(.thinnerStroke) }
        #expect(controller.width == .thin)
    }
}
