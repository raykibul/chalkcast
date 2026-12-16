import CoreGraphics

/// Finds figures under the pointer. Bounding boxes are checked first; outlines only for candidates.
///
/// Strokes and hollow shapes are hit on their line, filled shapes and text also inside.
@MainActor
public enum HitTester {
    /// The topmost figure at a point.
    public static func figure(at point: CGPoint, in document: CanvasDocument, tolerance: CGFloat = 5) -> Figure? {
        document.canvas.figures.last {
            hits(document.geometry(of: $0), from: point, to: point, tolerance: tolerance)
        }
    }

    /// Every figure touched by a straight move from one point to another, so fast eraser moves skip nothing.
    public static func figures(
        touchedFrom start: CGPoint,
        to end: CGPoint,
        in document: CanvasDocument,
        tolerance: CGFloat
    ) -> [Figure] {
        document.canvas.figures.filter {
            hits(document.geometry(of: $0), from: start, to: end, tolerance: tolerance)
        }
    }

    nonisolated static func hits(
        _ geometry: FigureGeometry,
        from start: CGPoint,
        to end: CGPoint,
        tolerance: CGFloat
    ) -> Bool {
        let reach = CGRect(corner: start, opposite: end).insetBy(dx: -tolerance, dy: -tolerance)
        guard !geometry.bounds.isNull, geometry.bounds.intersects(reach) else { return false }
        let path = Segment(start: start, end: end)
        if let interior = geometry.interior, contains(interior, start) || contains(interior, end) { return true }
        if geometry.polylines.isEmpty, let interior = geometry.interior {
            return segments(of: interior, isClosed: true).contains { $0.distance(to: path) <= tolerance }
        }
        let limit = geometry.figure.style.width / 2 + tolerance
        return geometry.polylines.contains { line in
            segments(of: line.points, isClosed: line.isClosed).contains { $0.distance(to: path) <= limit }
        }
    }

    private nonisolated static func segments(of points: [CGPoint], isClosed: Bool) -> some Sequence<Segment> {
        let count = points.count
        // A single point is a dot: one segment of length zero.
        let segmentCount = isClosed || count == 1 ? count : count - 1
        return (0..<max(segmentCount, 0)).lazy.map { Segment(start: points[$0], end: points[($0 + 1) % count]) }
    }

    private nonisolated static func contains(_ polygon: [CGPoint], _ point: CGPoint) -> Bool {
        var isInside = false
        var previous = polygon.last ?? .zero
        for corner in polygon {
            if (corner.y > point.y) != (previous.y > point.y) {
                let crossing =
                    corner.x + (point.y - corner.y) / (previous.y - corner.y) * (previous.x - corner.x)
                if point.x < crossing { isInside.toggle() }
            }
            previous = corner
        }
        return isInside
    }
}
