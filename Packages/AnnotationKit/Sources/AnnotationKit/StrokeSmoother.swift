import CoreGraphics

/// "Lazy brush" filter: the brush is pulled on a short string, so small jitters of the hand do not move it.
public struct StrokeSmoother: Sendable {
    /// Length of the string in points.
    public let radius: CGFloat
    private var brush: StrokePoint

    public init(start: StrokePoint, radius: CGFloat = 2) {
        self.radius = radius
        brush = start
    }

    /// Feeds one raw point. Returns the new brush position, or nil while the pointer is within the string's length.
    public mutating func add(_ point: StrokePoint) -> StrokePoint? {
        let distance = brush.location.distance(to: point.location)
        guard distance > radius else { return nil }
        brush.location = brush.location.interpolated(to: point.location, at: (distance - radius) / distance)
        // Tablets report noisy pressure; an unfiltered value makes the edge of the line ripple.
        brush.pressure += (point.pressure - brush.pressure) * 0.5
        brush.timestamp = point.timestamp
        return brush
    }
}

/// Collects the points of a freehand stroke, including straight parts drawn with Shift held.
struct StrokeBuilder {
    private var settled: [StrokePoint]
    private var smoother: StrokeSmoother
    private var tip: StrokePoint
    /// Start of the straight part while Shift is held.
    private var lineAnchor: StrokePoint?

    init(start: StrokePoint) {
        settled = [start]
        smoother = StrokeSmoother(start: start)
        tip = start
    }

    mutating func move(to point: StrokePoint, isStraight: Bool) {
        if isStraight {
            if lineAnchor == nil {
                settle(tip)
                lineAnchor = settled.last
            }
        } else {
            if lineAnchor != nil {
                // Shift was released: keep the straight part and go on freehand from its end.
                settled = points
                lineAnchor = nil
                smoother = StrokeSmoother(start: settled[settled.count - 1])
            }
            if let smoothed = smoother.add(point) { settled.append(smoothed) }
        }
        tip = point
    }

    /// Everything drawn so far. It ends at the real pointer position, so the line never trails behind the cursor.
    var points: [StrokePoint] {
        guard let anchor = lineAnchor else { return tip.location == settled.last?.location ? settled : settled + [tip] }
        // Intermediate points keep the curve fitting from bending the line near the anchor.
        let distance = anchor.location.distance(to: tip.location)
        guard distance > 0 else { return settled }
        let count = max(Int(distance / 12), 1)
        return settled
            + (1...count).map { step in
                StrokePoint(
                    location: anchor.location.interpolated(to: tip.location, at: CGFloat(step) / CGFloat(count)),
                    pressure: anchor.pressure,
                    timestamp: tip.timestamp
                )
            }
    }

    private mutating func settle(_ point: StrokePoint) {
        if settled.last?.location != point.location { settled.append(point) }
    }
}
