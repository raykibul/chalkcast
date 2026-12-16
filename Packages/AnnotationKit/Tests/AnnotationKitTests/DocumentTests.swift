import CoreGraphics
import Foundation
import Testing

@testable import AnnotationKit

@MainActor @Suite struct DocumentTests {
    let figures = (0..<5).map { makeFigure(.line, [point(CGFloat($0) * 10, 0), point(CGFloat($0) * 10, 50)]) }

    @Test func removalRestoresZOrder() {
        let document = CanvasDocument(canvas: CanvasModel(figures: figures))
        document.perform(RemoveFigures([figures[0].id, figures[2].id, figures[4].id], from: document.canvas))
        #expect(document.canvas.figures == [figures[1], figures[3]])
        document.undo()
        #expect(document.canvas.figures == figures)
        document.redo()
        #expect(document.canvas.figures == [figures[1], figures[3]])
    }

    @Test func clearIsOneUndoableStep() {
        let document = CanvasDocument(canvas: CanvasModel(figures: figures))
        document.clear()
        #expect(document.canvas.figures.isEmpty)
        document.undo()
        #expect(document.canvas.figures == figures)
        #expect(!document.canUndo)
    }

    @Test func replacingKeepsZOrder() {
        let document = CanvasDocument(canvas: CanvasModel(figures: figures))
        let moved = figures[1].moved(by: CGVector(dx: 5, dy: 5))
        document.perform(ReplaceFigures(with: [moved], in: document.canvas))
        #expect(document.canvas.figures[1] == moved)
        document.undo()
        #expect(document.canvas.figures == figures)
    }

    @Test func historyIsCapped() {
        let document = CanvasDocument()
        for _ in 0..<(CanvasDocument.historyLimit + 20) {
            document.perform(AddFigures([makeFigure(.line, [.zero, point(9, 9)])]))
        }
        var steps = 0
        while document.canUndo {
            document.undo()
            steps += 1
        }
        #expect(steps == 500)
        #expect(document.canvas.figures.count == 20)
    }

    @Test func changesWithoutEffectLeaveNoStep() {
        let document = CanvasDocument()
        document.clear()
        document.perform(RemoveFigures([UUID()], from: document.canvas))
        #expect(!document.canUndo)
        #expect(document.revision == 0)
    }

    @Test func newChangeDropsRedo() {
        let document = CanvasDocument()
        document.perform(AddFigures([figures[0]]))
        document.undo()
        #expect(document.canRedo)
        document.perform(AddFigures([figures[1]]))
        #expect(!document.canRedo)
    }

    @Test func revisionGrowsWithEveryChange() {
        let document = CanvasDocument()
        document.perform(AddFigures([figures[0]]))
        document.undo()
        document.redo()
        #expect(document.revision == 3)
    }

    @Test func geometryFollowsTheFigure() {
        let document = CanvasDocument(canvas: CanvasModel(figures: figures))
        let before = document.geometry(of: figures[0]).bounds
        let after = document.geometry(of: figures[0].moved(by: CGVector(dx: 100, dy: 0))).bounds
        #expect(after == before.offsetBy(dx: 100, dy: 0))
    }
}

@MainActor @Suite struct WhiteboardTests {
    @Test func pagesKeepTheirDrawings() {
        let board = WhiteboardDocument()
        #expect(!board.canGoToNextPage)
        let first = makeFigure(.line, [.zero, point(9, 9)])
        board.currentPage.perform(AddFigures([first]))
        board.goToNextPage()
        #expect(board.pages.count == 2)
        #expect(board.currentPage.canvas.figures.isEmpty)
        board.goToNextPage()
        #expect(board.pages.count == 2)
        board.goToPreviousPage()
        board.goToPreviousPage()
        #expect(board.currentPage.canvas.figures == [first])
    }

    @Test func jsonRoundTrip() throws {
        let board = WhiteboardDocument(background: BoardBackground(board: .green, pattern: .dots, spacing: 30))
        var figure = makeFigure(.text, [point(3, 4)], text: "Größe ∑ 你好")
        figure = figure.moved(by: CGVector(dx: 1, dy: 2))
        board.currentPage.perform(AddFigures([figure, makeFigure(.ellipse, [.zero, point(9, 9)], fill: .blue)]))
        board.goToNextPage()
        let restored = try WhiteboardDocument(jsonData: board.jsonData())
        #expect(restored.background == board.background)
        #expect(restored.pages.map(\.canvas) == board.pages.map(\.canvas))
        #expect(restored.currentPageIndex == 1)
    }

    @Test func deletingPagesNeverLeavesNone() {
        let board = WhiteboardDocument()
        let figures = (0..<3).map { makeFigure(.line, [.zero, point(9, CGFloat($0))]) }
        for figure in figures {
            board.goToNextPage()
            board.currentPage.perform(AddFigures([figure]))
        }
        board.goToPreviousPage()
        board.deleteCurrentPage()
        #expect(board.pages.map(\.canvas.figures) == [[figures[0]], [figures[2]]])
        #expect(board.currentPageIndex == 1)
        board.deleteCurrentPage()
        #expect(board.currentPage.canvas.figures == [figures[0]])
        board.deleteCurrentPage()
        #expect(board.pages.count == 1)
        #expect(board.currentPage.canvas.figures.isEmpty)
    }

    @Test func damagedJSONIsRejected() {
        #expect(throws: (any Error).self) { try WhiteboardDocument(jsonData: Data("{}".utf8)) }
    }
}
