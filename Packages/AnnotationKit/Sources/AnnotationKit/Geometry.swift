import CoreGraphics

extension CGPoint {
    static func + (point: CGPoint, offset: CGVector) -> CGPoint {
        CGPoint(x: point.x + offset.dx, y: point.y + offset.dy)
    }
    static func - (end: CGPoint, start: CGPoint) -> CGVector { CGVector(dx: end.x - start.x, dy: end.y - start.y) }

    func distance(to other: CGPoint) -> CGFloat { hypot(other.x - x, other.y - y) }

    func interpolated(to other: CGPoint, at fraction: CGFloat) -> CGPoint {
        CGPoint(x: x + (other.x - x) * fraction, y: y + (other.y - y) * fraction)
    }
}

extension CGVector {
    static func * (vector: CGVector, factor: CGFloat) -> CGVector {
        CGVector(dx: vector.dx * factor, dy: vector.dy * factor)
    }
    var length: CGFloat { hypot(dx, dy) }
    func cross(_ other: CGVector) -> CGFloat { dx * other.dy - dy * other.dx }
    func dot(_ other: CGVector) -> CGFloat { dx * other.dx + dy * other.dy }
}

extension CGRect {
    init(corner: CGPoint, opposite: CGPoint) {
        self.init(
            x: min(corner.x, opposite.x),
            y: min(corner.y, opposite.y),
            width: abs(corner.x - opposite.x),
            height: abs(corner.y - opposite.y)
        )
    }

    /// The smallest rectangle around the points; null when there are none.
    init(around points: some Sequence<CGPoint>) {
        var low = CGPoint(x: CGFloat.infinity, y: CGFloat.infinity)
        var high = CGPoint(x: -CGFloat.infinity, y: -CGFloat.infinity)
        for point in points {
            low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
            high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
        }
        self = low.x <= high.x ? CGRect(corner: low, opposite: high) : .null
    }
}

/// A straight piece of a path, used for hit-testing.
struct Segment {
    var start: CGPoint
    var end: CGPoint

    func distance(to point: CGPoint) -> CGFloat {
        let direction = end - start
        let lengthSquared = direction.dot(direction)
        guard lengthSquared > 0 else { return start.distance(to: point) }
        let fraction = min(max((point - start).dot(direction) / lengthSquared, 0), 1)
        return start.interpolated(to: end, at: fraction).distance(to: point)
    }

    func distance(to other: Segment) -> CGFloat {
        if crosses(other) { return 0 }
        return min(
            distance(to: other.start),
            distance(to: other.end),
            other.distance(to: start),
            other.distance(to: end)
        )
    }

    private func crosses(_ other: Segment) -> Bool {
        let mine = end - start
        let theirs = other.end - other.start
        let side1 = mine.cross(other.start - start)
        let side2 = mine.cross(other.end - start)
        let side3 = theirs.cross(start - other.start)
        let side4 = theirs.cross(end - other.start)
        return side1 * side2 < 0 && side3 * side4 < 0
    }
}
