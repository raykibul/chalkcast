import AnnotationKit
import CoreGraphics
import Foundation

/// A value snapshot of everything a canvas shows, taken on the main actor and drawn on the render thread.
public struct CanvasScene: Sendable {
    public var documentID: UUID
    public var revision: Int
    public var figures: [Figure]
    /// Figures left out of the committed content because they are being moved, edited or erased.
    public var hiddenFigureIDs: Set<Figure.ID>
    /// Nil for a transparent overlay.
    public var background: BoardBackground?
    public var live: LiveContent

    public init(
        documentID: UUID = UUID(),
        revision: Int = 0,
        figures: [Figure],
        hiddenFigureIDs: Set<Figure.ID> = [],
        background: BoardBackground? = nil,
        live: LiveContent = LiveContent()
    ) {
        self.documentID = documentID
        self.revision = revision
        self.figures = figures
        self.hiddenFigureIDs = hiddenFigureIDs
        self.background = background
        self.live = live
    }

    @MainActor
    public init(controller: ToolController, background: BoardBackground? = nil) {
        self.init(
            documentID: controller.document.id,
            revision: controller.document.revision,
            figures: controller.document.canvas.figures,
            hiddenFigureIDs: controller.hiddenFigureIDs,
            background: background,
            live: controller.liveContent
        )
    }

    /// The committed content without anything live, for example to export a whiteboard page as an image.
    @MainActor
    public init(document: CanvasDocument, background: BoardBackground? = nil) {
        self.init(
            documentID: document.id,
            revision: document.revision,
            figures: document.canvas.figures,
            background: background
        )
    }
}

/// Size of the canvas in points and pixels per point.
public struct CanvasViewport: Sendable, Equatable {
    public var size: CGSize
    public var scale: CGFloat

    public init(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
    }

    var pixelWidth: Int { Int((size.width * scale).rounded(.up)) }
    var pixelHeight: Int { Int((size.height * scale).rounded(.up)) }
    var isEmpty: Bool { pixelWidth < 1 || pixelHeight < 1 }

    /// The smallest whole-pixel rectangle around an area in points, cut to the canvas. Null if outside.
    func pixelRect(around area: CGRect) -> CGRect {
        let scaled = CGRect(
            x: area.minX * scale,
            y: area.minY * scale,
            width: area.width * scale,
            height: area.height * scale
        )
        let visible = scaled.integral.intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        return visible.isEmpty ? .null : visible
    }
}

/// Decides when the committed content has to be drawn again.
struct CommittedKey: Equatable {
    private let documentID: UUID
    private let revision: Int
    private let hiddenFigureIDs: Set<Figure.ID>
    private let background: BoardBackground?
    private let viewport: CanvasViewport

    init(_ scene: CanvasScene, _ viewport: CanvasViewport) {
        documentID = scene.documentID
        revision = scene.revision
        hiddenFigureIDs = scene.hiddenFigureIDs
        background = scene.background
        self.viewport = viewport
    }
}
