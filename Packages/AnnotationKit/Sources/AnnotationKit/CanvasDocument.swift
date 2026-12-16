import CoreGraphics
import Foundation
import Observation

/// A canvas with its undo history. The canvas changes only through commands.
@MainActor @Observable
public final class CanvasDocument: Identifiable {
    public static let historyLimit = 500

    public nonisolated let id = UUID()
    public private(set) var canvas: CanvasModel
    /// Goes up with every change of `canvas`; renderers compare it to decide whether to redraw committed content.
    public private(set) var revision = 0
    private var undoStack: [any CanvasCommand] = []
    private var redoStack: [any CanvasCommand] = []
    @ObservationIgnored private var geometryCache: [Figure.ID: FigureGeometry] = [:]

    public init(canvas: CanvasModel = CanvasModel()) { self.canvas = canvas }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Applies a command and records it. A command that changes nothing leaves no undo step.
    public func perform(_ command: any CanvasCommand) {
        var changed = canvas
        command.apply(to: &changed)
        guard changed != canvas else { return }
        update(to: changed)
        undoStack.append(command)
        if undoStack.count > Self.historyLimit { undoStack.removeFirst(undoStack.count - Self.historyLimit) }
        redoStack.removeAll()
    }

    public func undo() {
        guard let command = undoStack.popLast() else { return }
        var changed = canvas
        command.revert(in: &changed)
        update(to: changed)
        redoStack.append(command)
    }

    public func redo() {
        guard let command = redoStack.popLast() else { return }
        var changed = canvas
        command.apply(to: &changed)
        update(to: changed)
        undoStack.append(command)
    }

    /// Removes all drawings as one undoable step.
    public func clear() { perform(RemoveFigures(clearing: canvas)) }

    /// Bounding box and hit-test outline of a figure, computed once per version of that figure.
    public func geometry(of figure: Figure) -> FigureGeometry {
        // Comparing is cheap: unchanged point arrays share storage, which Array equality checks first.
        if let cached = geometryCache[figure.id], cached.figure == figure { return cached }
        let geometry = FigureGeometry(figure)
        geometryCache[figure.id] = geometry
        return geometry
    }

    private func update(to changed: CanvasModel) {
        canvas = changed
        revision += 1
        if geometryCache.count > 2 * changed.figures.count + 64 {
            let ids = Set(changed.figures.map(\.id))
            geometryCache = geometryCache.filter { ids.contains($0.key) }
        }
    }
}
