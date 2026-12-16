import CoreGraphics

/// The canvas-space outline of a figure with its bounding box. `CanvasDocument` caches one per figure.
public struct FigureGeometry: Sendable {
    /// A path through the middle of the drawn line.
    public struct Polyline: Sendable, Equatable {
        public var points: [CGPoint]
        public var isClosed: Bool
        /// False for parts that stay solid when the figure is dashed (arrow heads).
        public var canDash: Bool
    }

    public let figure: Figure
    public let polylines: [Polyline]
    /// The area that counts as part of the figure: the interior of a filled shape, or the box of a text.
    public let interior: [CGPoint]?
    /// Extent without line width; the frame that resize handles sit on.
    public let contentBox: CGRect
    /// Extent including line width.
    public let bounds: CGRect

    public init(_ figure: Figure) {
        self.figure = figure
        if figure.kind == .text {
            let placement = figure.textPlacement
            let size = TextLayout(figure.text ?? "", fontSize: placement.fontSize).size
            contentBox = CGRect(origin: placement.origin, size: size)
            polylines = []
            interior = Self.corners(of: contentBox)
            bounds = contentBox
            return
        }
        polylines = Self.polylines(of: figure)
        let isFilled = figure.style.fill != nil && polylines.first?.isClosed == true
        interior = isFilled ? polylines.first?.points : nil
        contentBox = CGRect(around: (polylines.first?.points ?? []))
        let outline = CGRect(around: polylines.lazy.flatMap(\.points))
        bounds = outline.isNull ? .null : outline.insetBy(dx: -figure.style.width / 2, dy: -figure.style.width / 2)
    }

    private static func polylines(of figure: Figure) -> [Polyline] {
        let transform = figure.transform
        guard let first = figure.points.first?.location, let last = figure.points.last?.location else { return [] }
        // Corners are computed before the transform, so any affine transform keeps the shape right.
        func shape(_ points: [CGPoint]) -> [Polyline] {
            [Polyline(points: points.map { $0.applying(transform) }, isClosed: true, canDash: true)]
        }
        let box = CGRect(corner: first, opposite: last)
        switch figure.kind {
        case .stroke, .highlighter, .laser:
            let points = figure.points.map { $0.location.applying(transform) }
            return [Polyline(points: points, isClosed: false, canDash: false)]
        case .line:
            return [line(from: first.applying(transform), to: last.applying(transform))]
        case .arrow:
            let start = first.applying(transform)
            let tip = last.applying(transform)
            let head = arrowHead(from: start, to: tip, width: figure.style.width)
            return [line(from: start, to: tip), Polyline(points: head, isClosed: false, canDash: false)]
        case .rect:
            return shape(corners(of: box))
        case .diamond:
            return shape([
                CGPoint(x: box.midX, y: box.minY), CGPoint(x: box.maxX, y: box.midY),
                CGPoint(x: box.midX, y: box.maxY), CGPoint(x: box.minX, y: box.midY),
            ])
        case .ellipse:
            let count = min(max(Int(max(box.width, box.height).squareRoot() * 5), 24), 240)
            return shape(
                (0..<count).map { step in
                    let angle = CGFloat(step) / CGFloat(count) * 2 * .pi
                    return CGPoint(x: box.midX + cos(angle) * box.width / 2, y: box.midY + sin(angle) * box.height / 2)
                }
            )
        case .text:
            return []
        }
    }

    private static func line(from start: CGPoint, to end: CGPoint) -> Polyline {
        Polyline(points: [start, end], isClosed: false, canDash: true)
    }

    private static func corners(of box: CGRect) -> [CGPoint] {
        [
            CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
            CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
        ]
    }

    private static func arrowHead(from start: CGPoint, to tip: CGPoint, width: Double) -> [CGPoint] {
        let direction = tip - start
        guard direction.length > 0 else { return [tip] }
        // Short arrows get a smaller head, so the head never swallows the shaft.
        let length = min(10 + width * 3, direction.length * 0.6)
        let back = atan2(-direction.dy, -direction.dx)
        func barb(_ angle: CGFloat) -> CGPoint {
            CGPoint(x: tip.x + cos(back + angle) * length, y: tip.y + sin(back + angle) * length)
        }
        return [barb(.pi / 6), tip, barb(-.pi / 6)]
    }
}
