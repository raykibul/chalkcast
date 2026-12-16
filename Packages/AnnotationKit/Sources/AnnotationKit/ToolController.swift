import CoreGraphics
import Foundation
import Observation

/// Turns pointer and key input into live content and undoable commands on a document.
///
/// The document changes only when a gesture ends. While figures are moved, resized, erased or edited, they are
/// listed in `hiddenFigureIDs` (not drawn with the committed content) and, where visible, in `liveContent`.
@MainActor @Observable
public final class ToolController {
    /// Use `switchDocument(to:)` to change it, for example to another whiteboard page.
    public private(set) var document: CanvasDocument

    public var tool: Tool = .pen {
        didSet {
            guard tool != oldValue else { return }
            endInteraction()
            selectedIDs = []
            hover = nil
            if tool.isShape { lastShape = tool }
        }
    }
    /// Change with `setColor(_:)` or `selectColor(slot:)`.
    public private(set) var color: InkColor
    /// Change with `setWidth(_:)`.
    public private(set) var width: WidthPreset = .medium
    public var palette: [InkColor] = InkColor.defaultPalette
    /// Line width in points of each preset, for new figures.
    public var presetWidths: [WidthPreset: Double] = [:]
    /// Style of new shapes only.
    public var shapeFill: InkColor?
    public var shapeDash: [Double] = []
    /// Seconds until a laser trail is gone.
    public var laserLifetime: TimeInterval = 0.8
    /// Seconds until a finished fade pen stroke is gone.
    public var fadePenLifetime: TimeInterval = 2
    public var eraserRadius: CGFloat = 8

    /// The text being typed, if any. `CanvasLayerView` shows an editor for it.
    public private(set) var textSession: TextEditingSession?

    private var selectedIDs: Set<Figure.ID> = []
    private var drawing: Figure?
    private var transients: [TransientStroke] = []
    private var erasedIDs: Set<Figure.ID> = []
    private var dragged: [Figure] = []
    private var rubberBand: CGRect?
    private var hover: CGPoint?
    private var lastShape: Tool = .rect

    private enum Gesture {
        case none
        case stroke(StrokeBuilder)
        case shape(start: CGPoint)
        case laser(trail: Figure.ID)
        case erase(last: CGPoint)
        case move(start: CGPoint, originals: [Figure])
        case resize(ResizeHandle, original: Figure, contentBox: CGRect, grabOffset: CGVector)
        case rubberBand(start: CGPoint, base: Set<Figure.ID>)
    }
    @ObservationIgnored private var gesture = Gesture.none
    @ObservationIgnored private var lastInput: PointerInput?

    /// Movements below this many points count as a click.
    private static let dragThreshold: CGFloat = 3
    private static let handleReach: CGFloat = 9
    static let highlighterOpacity = 0.4

    public init(document: CanvasDocument) {
        self.document = document
        color = InkColor.defaultPalette[0]
    }

    // MARK: State for rendering

    /// Committed figures that must not be drawn right now.
    public var hiddenFigureIDs: Set<Figure.ID> {
        var ids = erasedIDs.union(dragged.map(\.id))
        if let edited = textSession?.figureID { ids.insert(edited) }
        return ids
    }

    public var liveContent: LiveContent {
        var content = LiveContent()
        content.figures = dragged + (drawing.map { [$0] } ?? [])
        content.transients = transients
        if let hover {
            switch tool {
            case .laser: content.laserDot = .init(center: hover, style: style(for: .laser))
            case .eraser: content.eraser = .init(center: hover, radius: eraserRadius)
            default: break
            }
        }
        content.selection = selectionOverlay
        return content
    }

    /// The selected figures, as they currently look.
    public var selection: [Figure] {
        guard !selectedIDs.isEmpty else { return [] }
        let moving = Dictionary(uniqueKeysWithValues: dragged.map { ($0.id, $0) })
        return document.canvas.figures.filter { selectedIDs.contains($0.id) }.map { moving[$0.id] ?? $0 }
    }

    private var selectionOverlay: SelectionOverlay? {
        let selected = selection
        guard !selected.isEmpty || rubberBand != nil else { return nil }
        var overlay = SelectionOverlay()
        overlay.frames = selected.map { document.geometry(of: $0).bounds }
        if let only = selected.first, selected.count == 1 {
            overlay.handles = only.resizeHandles(contentBox: document.geometry(of: only).contentBox)
        }
        overlay.rubberBand = rubberBand
        return overlay
    }

    /// Drops laser trails and fade pen strokes whose time is over.
    public func removeExpiredStrokes(at time: TimeInterval) {
        if transients.contains(where: { $0.isExpired(at: time) }) { transients.removeAll { $0.isExpired(at: time) } }
    }

    // MARK: Pointer

    public func pointerDown(_ input: PointerInput) {
        cancelGesture()
        removeExpiredStrokes(at: input.timestamp)
        lastInput = input
        let point = StrokePoint(location: input.location, pressure: input.pressure, timestamp: input.timestamp)
        switch tool {
        case .pen, .highlighter, .fadePen:
            drawing = newFigure(points: [point], at: input.timestamp)
            gesture = .stroke(StrokeBuilder(start: point))
        case .line, .arrow, .rect, .ellipse, .diamond:
            gesture = .shape(start: input.location)
        case .laser:
            let trail = newFigure(points: [point], at: input.timestamp)
            transients.append(TransientStroke(figure: trail, lifetime: laserLifetime, endedAt: input.timestamp))
            gesture = .laser(trail: trail.id)
            hover = input.location
        case .eraser:
            gesture = .erase(last: input.location)
            hover = input.location
            erase(from: input.location, to: input.location)
        case .text:
            commitText()
            beginText(at: input.location, timestamp: input.timestamp)
        case .select:
            commitText()
            beginSelecting(input)
        }
    }

    /// The pointer moved with the button held.
    public func pointerMoved(_ input: PointerInput) {
        lastInput = input
        let location = input.location
        let isShiftDown = input.modifiers.contains(.shift)
        switch gesture {
        case .none:
            break
        case .stroke(var builder):
            let point = StrokePoint(location: location, pressure: input.pressure, timestamp: input.timestamp)
            builder.move(to: point, isStraight: isShiftDown)
            gesture = .stroke(builder)
            drawing?.points = builder.points
        case .shape(let start):
            guard let kind = tool.figureKind else { return }
            let end = Figure.shapeEnd(for: kind, from: start, to: location, constrained: isShiftDown)
            let points = [start, end].map { StrokePoint(location: $0, timestamp: input.timestamp) }
            if drawing == nil { drawing = newFigure(points: points, at: input.timestamp) }
            drawing?.points = points
        case .laser(let trail):
            hover = location
            extendLaser(trail, to: location, at: input.timestamp)
        case .erase(let last):
            hover = location
            gesture = .erase(last: location)
            erase(from: last, to: location)
        case .move(let start, let originals):
            let offset = location - start
            guard !dragged.isEmpty || offset.length >= Self.dragThreshold else { return }
            dragged = originals.map { $0.moved(by: offset) }
        case .resize(let handle, let original, let box, let grabOffset):
            let target = location + grabOffset
            dragged = [original.resized(handle, to: target, contentBox: box, constrained: isShiftDown)]
        case .rubberBand(let start, let base):
            let band = CGRect(corner: start, opposite: location)
            rubberBand = band
            let inside = document.canvas.figures.filter { document.geometry(of: $0).bounds.intersects(band) }
            selectedIDs = base.union(inside.map(\.id))
        }
    }

    public func pointerUp(_ input: PointerInput) {
        // Tablets report zero pressure when the pen lifts, which must not thin out the end of the line.
        var last = input
        last.pressure = lastInput?.pressure ?? input.pressure
        if let previous = lastInput, previous.location != input.location { pointerMoved(last) }
        let finished = gesture
        gesture = .none
        switch finished {
        case .none, .laser:
            break
        case .stroke:
            finishStroke(at: input.timestamp)
        case .shape(let start):
            // A click without a drag draws nothing.
            if let shape = drawing, let end = shape.points.last, start.distance(to: end.location) >= Self.dragThreshold
            {
                document.perform(AddFigures([shape]))
            }
            drawing = nil
        case .erase:
            document.perform(RemoveFigures(erasedIDs, from: document.canvas))
            erasedIDs = []
        case .move, .resize:
            document.perform(ReplaceFigures(with: dragged, in: document.canvas))
            dragged = []
        case .rubberBand:
            rubberBand = nil
        }
    }

    /// The pointer moved without a button held. Moves the laser dot and the eraser ring.
    public func pointerHovered(_ location: CGPoint?) {
        guard tool == .laser || tool == .eraser || hover != nil else { return }
        hover = location
    }

    /// Shift was pressed or released while the pointer stands still.
    public func modifiersChanged(_ modifiers: InputModifiers) {
        guard var input = lastInput, input.modifiers != modifiers else { return }
        input.modifiers = modifiers
        switch gesture {
        case .stroke, .shape, .resize: pointerMoved(input)
        default: break
        }
    }

    /// Drops an unfinished gesture without changing the document. Returns false if there was none.
    @discardableResult
    public func cancelGesture() -> Bool {
        if case .none = gesture { return false }
        gesture = .none
        drawing = nil
        dragged = []
        erasedIDs = []
        rubberBand = nil
        return true
    }

    // MARK: Style

    /// Sets the color for new figures, and recolors the text being typed or else the selected figures (one undo step).
    public func setColor(_ color: InkColor) {
        self.color = color
        restyle { style, _ in style.color = color }
    }

    /// Selects a palette slot, starting at 0.
    public func selectColor(slot: Int) {
        if palette.indices.contains(slot) { setColor(palette[slot]) }
    }

    /// Sets the width for new figures (for text: the font size), and applies it like `setColor(_:)` does.
    public func setWidth(_ width: WidthPreset) {
        self.width = width
        restyle { style, kind in style.width = lineWidth(for: kind) }
    }

    /// A highlighter covers a line of text, so it is much wider.
    private func lineWidth(for kind: Figure.Kind) -> Double {
        let base = presetWidths[width] ?? width.defaultWidth
        return kind == .highlighter ? 4 + base * 4 : base
    }

    private func restyle(_ change: (inout Figure.Style, Figure.Kind) -> Void) {
        if var session = textSession {
            change(&session.figure.style, .text)
            textSession = session
            return
        }
        guard !selectedIDs.isEmpty else { return }
        cancelGesture()
        let restyled = selection.map { figure in
            var copy = figure
            change(&copy.style, figure.kind)
            return copy
        }
        document.perform(ReplaceFigures(with: restyled, in: document.canvas))
    }

    private func style(for kind: Figure.Kind) -> Figure.Style {
        var style = Figure.Style(color: color, width: lineWidth(for: kind))
        if kind == .highlighter { style.opacity = Self.highlighterOpacity }
        if tool.isShape { style.dash = shapeDash }
        if [.rect, .ellipse, .diamond].contains(kind) { style.fill = shapeFill }
        return style
    }

    private func newFigure(points: [StrokePoint], at time: TimeInterval) -> Figure {
        let kind = tool.figureKind ?? .stroke
        return Figure(kind: kind, style: style(for: kind), points: points, createdAt: time)
    }

    // MARK: Document actions

    /// Finishes typing first, so undo right after typing removes the new text. During an unfinished gesture it only
    /// drops that gesture.
    public func undo() {
        if cancelGesture() { return }
        commitText()
        document.undo()
    }

    public func redo() {
        endInteraction()
        document.redo()
    }

    /// Removes all drawings as one undoable step. Laser and fade pen strokes go too.
    public func clear() {
        endInteraction()
        transients = []
        selectedIDs = []
        document.clear()
    }

    public func deleteSelection() {
        cancelGesture()
        document.perform(RemoveFigures(selectedIDs, from: document.canvas))
        selectedIDs = []
    }

    /// Commits typed text to the current document, then continues on another one.
    public func switchDocument(to document: CanvasDocument) {
        guard document !== self.document else { return }
        endInteraction()
        transients = []
        selectedIDs = []
        self.document = document
    }

    /// Call when draw mode ends: commits typed text, drops an unfinished gesture and the selection.
    public func endDrawing() {
        endInteraction()
        selectedIDs = []
        hover = nil
    }

    private func endInteraction() {
        cancelGesture()
        commitText()
    }

    /// Carries out a draw-mode key. Returns false for actions the caller has to handle: page changes, and
    /// `.exit` when there was no text or gesture to end first.
    @discardableResult
    public func perform(_ action: DrawModeAction) -> Bool {
        switch action {
        case .selectTool(let tool): self.tool = tool
        case .cycleShapes:
            if let index = Tool.shapes.firstIndex(of: tool) {
                tool = Tool.shapes[(index + 1) % Tool.shapes.count]
            } else {
                tool = lastShape
            }
        case .selectColor(let slot): selectColor(slot: slot)
        case .widerStroke: setWidth(width.wider)
        case .thinnerStroke: setWidth(width.thinner)
        case .undo: undo()
        case .redo: redo()
        case .deleteSelection: deleteSelection()
        case .nextPage, .previousPage:
            // The page is about to change, so typed text goes to the page it was typed on.
            endInteraction()
            return false
        case .exit:
            if textSession != nil {
                commitText()
                return true
            }
            return cancelGesture()
        }
        return true
    }

    // MARK: Text

    /// Starts typing at a point, or edits the text figure that is already there.
    public func beginText(at location: CGPoint, timestamp: TimeInterval) {
        commitText()
        if let figure = HitTester.figure(at: location, in: document), figure.kind == .text {
            edit(figure)
            return
        }
        let style = Figure.Style(color: color, width: lineWidth(for: .text))
        // The click marks the middle of the first line, where the text cursor appears.
        let lineHeight = TextLayout("", fontSize: style.fontSize).lineHeight
        let origin = CGPoint(x: location.x, y: location.y - lineHeight / 2)
        let point = StrokePoint(location: origin, timestamp: timestamp)
        textSession = TextEditingSession(
            figure: Figure(kind: .text, style: style, points: [point], text: "", createdAt: timestamp),
            original: nil
        )
    }

    public func updateText(_ text: String) { textSession?.figure.text = text }

    /// Puts the typed text on the canvas as one undo step. Empty text removes the figure, or adds none.
    public func commitText() {
        guard let session = textSession else { return }
        textSession = nil
        let isEmpty = (session.figure.text ?? "").allSatisfy(\.isWhitespace)
        switch (session.original, isEmpty) {
        case (nil, true): break
        case (nil, false): document.perform(AddFigures([session.figure]))
        case (let original?, true): document.perform(RemoveFigures([original.id], from: document.canvas))
        case (_?, false): document.perform(ReplaceFigures(with: [session.figure], in: document.canvas))
        }
    }

    /// Stops typing and keeps the canvas as it was.
    public func cancelText() { textSession = nil }

    private func edit(_ figure: Figure) {
        selectedIDs = []
        textSession = TextEditingSession(figure: figure, original: figure)
    }

    // MARK: Gesture details

    private func finishStroke(at time: TimeInterval) {
        guard let stroke = drawing else { return }
        drawing = nil
        if tool == .fadePen {
            transients.append(TransientStroke(figure: stroke, lifetime: fadePenLifetime, endedAt: time))
        } else {
            document.perform(AddFigures([stroke]))
        }
    }

    private func extendLaser(_ id: Figure.ID, to location: CGPoint, at time: TimeInterval) {
        let point = StrokePoint(location: location, timestamp: time)
        guard let index = transients.firstIndex(where: { $0.id == id }) else {
            // The pointer rested until the whole trail had faded: start a new one.
            let trail = newFigure(points: [point], at: time)
            transients.append(TransientStroke(figure: trail, lifetime: laserLifetime, endedAt: time))
            gesture = .laser(trail: trail.id)
            return
        }
        // Points that have faded are dropped, so a laser held down for minutes stays cheap.
        let lifetime = transients[index].lifetime
        transients[index].figure.points.removeAll { $0.timestamp + lifetime <= time }
        transients[index].figure.points.append(point)
        transients[index].endedAt = time
    }

    private func erase(from start: CGPoint, to end: CGPoint) {
        let touched = HitTester.figures(touchedFrom: start, to: end, in: document, tolerance: eraserRadius)
        let ids = Set(touched.map(\.id))
        if !ids.isSubset(of: erasedIDs) { erasedIDs.formUnion(ids) }
    }

    private func beginSelecting(_ input: PointerInput) {
        let location = input.location
        let selected = selection
        if let only = selected.first, selected.count == 1 {
            let box = document.geometry(of: only).contentBox
            let handles = only.resizeHandles(contentBox: box)
            let nearest = handles.min { $0.center.distance(to: location) < $1.center.distance(to: location) }
            if let nearest, nearest.center.distance(to: location) <= Self.handleReach {
                let grabOffset = nearest.center - location
                gesture = .resize(nearest.kind, original: only, contentBox: box, grabOffset: grabOffset)
                return
            }
        }
        let addsToSelection = input.modifiers.contains(.shift)
        guard let figure = HitTester.figure(at: location, in: document) else {
            if !addsToSelection { selectedIDs = [] }
            gesture = .rubberBand(start: location, base: selectedIDs)
            return
        }
        if figure.kind == .text, input.clickCount == 2 {
            edit(figure)
            return
        }
        if addsToSelection {
            selectedIDs.formSymmetricDifference([figure.id])
        } else if !selectedIDs.contains(figure.id) {
            selectedIDs = [figure.id]
        }
        gesture = .move(start: location, originals: selection)
    }
}

/// Text being typed into a new or an existing text figure.
public struct TextEditingSession: Sendable, Equatable {
    /// The figure with the text and style typed so far. Its `textPlacement` says where the editor goes.
    public fileprivate(set) var figure: Figure
    fileprivate let original: Figure?

    /// The figure being edited, or nil for new text.
    public var figureID: Figure.ID? { original?.id }
}
