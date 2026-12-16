import CoreGraphics
import Foundation
import Observation

/// What lies behind the drawings on a board.
public struct BoardBackground: Codable, Sendable, Equatable {
    public enum Board: String, CaseIterable, Codable, Sendable { case white, black, green }
    public enum Pattern: String, CaseIterable, Codable, Sendable { case plain, grid, lines, dots }

    public var board: Board
    public var pattern: Pattern
    /// Distance between grid lines in points.
    public var spacing: Double

    public init(board: Board = .white, pattern: Pattern = .plain, spacing: Double = 40) {
        self.board = board
        self.pattern = pattern
        self.spacing = spacing
    }

    public var isDark: Bool { board != .white }

    public var color: InkColor {
        switch board {
        case .white: InkColor(hex: 0xFFFFFF)
        case .black: InkColor(hex: 0x1C1C1E)
        case .green: InkColor(hex: 0x2A5C45)
        }
    }

    public var patternColor: InkColor {
        isDark ? InkColor(hex: 0xFFFFFF, alpha: 0.16) : InkColor(hex: 0x1E3A5F, alpha: 0.18)
    }
}

/// A board with one or more pages. Each page has its own drawings and undo history.
@MainActor @Observable
public final class WhiteboardDocument {
    public var background: BoardBackground
    /// Never empty.
    public private(set) var pages: [CanvasDocument]
    public private(set) var currentPageIndex: Int

    public init(background: BoardBackground = BoardBackground()) {
        self.background = background
        pages = [CanvasDocument()]
        currentPageIndex = 0
    }

    public var currentPage: CanvasDocument { pages[currentPageIndex] }
    public var canGoToPreviousPage: Bool { currentPageIndex > 0 }
    /// False only on an empty last page, where a new page would just be another empty one.
    public var canGoToNextPage: Bool {
        currentPageIndex < pages.count - 1 || !currentPage.canvas.figures.isEmpty
    }

    /// Goes to the next page; after the last page it adds a new one. Afterwards pass `currentPage` to
    /// `ToolController.switchDocument(to:)`. If the change did not come from a key that went through
    /// `ToolController.perform(_:)`, call `commitText()` before, since text may be all there is on the page.
    public func goToNextPage() {
        guard canGoToNextPage else { return }
        if currentPageIndex == pages.count - 1 { pages.append(CanvasDocument()) }
        currentPageIndex += 1
    }

    public func goToPreviousPage() {
        if canGoToPreviousPage { currentPageIndex -= 1 }
    }

    /// Removes the current page with its undo history and shows the next one, or the one before if it was the last. The
    /// only page is replaced by an empty one. This cannot be undone. See `goToNextPage()` for what to do around it.
    public func deleteCurrentPage() {
        pages.remove(at: currentPageIndex)
        if pages.isEmpty { pages = [CanvasDocument()] }
        currentPageIndex = min(currentPageIndex, pages.count - 1)
    }

    // MARK: Saving

    /// All pages as they are now, to be turned into JSON off the main thread. Undo history is not saved.
    public struct Snapshot: Sendable {
        fileprivate var saved: SavedBoard

        public func jsonData() throws -> Data { try JSONEncoder().encode(saved) }
    }

    fileprivate struct SavedBoard: Codable {
        var version = 1
        var background: BoardBackground
        var pages: [CanvasModel]
        var currentPage: Int
    }

    public var snapshot: Snapshot {
        Snapshot(
            saved: SavedBoard(background: background, pages: pages.map(\.canvas), currentPage: currentPageIndex)
        )
    }

    /// JSON of all pages. The caller decides where the file goes.
    public func jsonData() throws -> Data { try snapshot.jsonData() }

    public convenience init(jsonData: Data) throws {
        let saved = try JSONDecoder().decode(SavedBoard.self, from: jsonData)
        guard saved.version == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Unknown board version"))
        }
        self.init(background: saved.background)
        if !saved.pages.isEmpty { pages = saved.pages.map(CanvasDocument.init(canvas:)) }
        currentPageIndex = min(max(saved.currentPage, 0), pages.count - 1)
    }
}
