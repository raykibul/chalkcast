import Foundation

/// A reversible change. Commands carry everything both directions need, as values.
public protocol CanvasCommand: Sendable {
    func apply(to canvas: inout CanvasModel)
    /// Called only on the state that `apply` left behind.
    func revert(in canvas: inout CanvasModel)
}

/// Adds figures on top.
public struct AddFigures: CanvasCommand {
    public let figures: [Figure]

    public init(_ figures: [Figure]) { self.figures = figures }

    public func apply(to canvas: inout CanvasModel) { canvas.figures.append(contentsOf: figures) }

    public func revert(in canvas: inout CanvasModel) {
        let ids = Set(figures.map(\.id))
        canvas.figures.removeAll { ids.contains($0.id) }
    }
}

/// Removes figures and remembers where they were, so that undo restores the z-order. Also used for "clear".
public struct RemoveFigures: CanvasCommand {
    /// Ascending by index.
    private let removed: [(index: Int, figure: Figure)]

    public init(_ ids: Set<Figure.ID>, from canvas: CanvasModel) {
        removed = canvas.figures.enumerated().filter { ids.contains($0.element.id) }.map { ($0.offset, $0.element) }
    }

    /// Removes everything.
    public init(clearing canvas: CanvasModel) {
        removed = canvas.figures.enumerated().map { ($0.offset, $0.element) }
    }

    public func apply(to canvas: inout CanvasModel) {
        let ids = Set(removed.map(\.figure.id))
        canvas.figures.removeAll { ids.contains($0.id) }
    }

    public func revert(in canvas: inout CanvasModel) {
        for entry in removed { canvas.figures.insert(entry.figure, at: min(entry.index, canvas.figures.count)) }
    }
}

/// Replaces figures in place, keeping their z-order: move, resize, restyle and text edits.
public struct ReplaceFigures: CanvasCommand {
    private let before: [Figure]
    private let after: [Figure]

    /// Figures in `after` that are not on the canvas are ignored.
    public init(with after: [Figure], in canvas: CanvasModel) {
        let replacements = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        before = canvas.figures.filter { replacements[$0.id] != nil }
        self.after = before.compactMap { replacements[$0.id] }
    }

    public func apply(to canvas: inout CanvasModel) { replace(with: after, in: &canvas) }
    public func revert(in canvas: inout CanvasModel) { replace(with: before, in: &canvas) }

    private func replace(with figures: [Figure], in canvas: inout CanvasModel) {
        let byID = Dictionary(uniqueKeysWithValues: figures.map { ($0.id, $0) })
        for index in canvas.figures.indices {
            if let figure = byID[canvas.figures[index].id] { canvas.figures[index] = figure }
        }
    }
}
