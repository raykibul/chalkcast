import CoreGraphics

/// The filled area of a line with round caps and joins and varying width.
///
/// Both renderers draw exactly this geometry: Core Graphics fills `path`, Metal draws `triangles()`. Pieces may
/// overlap, so translucent lines must be painted with a non-zero fill or a stencil, never triangle by triangle.
public struct StrokeOutline: Sendable {
    /// A point on the center of the line and half the line width there.
    public struct Sample: Sendable, Equatable {
        public var center: CGPoint
        public var radius: CGFloat

        public init(center: CGPoint, radius: CGFloat) {
            self.center = center
            self.radius = radius
        }
    }

    private enum Piece {
        /// Matching points on the left and right edge.
        case strip(left: [CGPoint], right: [CGPoint])
        case disc(Sample)
        case polygon([CGPoint])
    }

    private var pieces: [Piece] = []

    /// A filled convex area.
    public init(convexPolygon points: [CGPoint]) { pieces = [.polygon(points)] }

    /// A line through samples; corners are rounded. With `isSmooth`, an open line becomes a curve.
    public init(samples: [Sample], isClosed: Bool = false, isSmooth: Bool = false) {
        append(isSmooth && !isClosed ? Self.smoothed(samples) : samples, isClosed: isClosed)
    }

    /// Filled circles, such as the dots of a board.
    public init(discs: [Sample]) { pieces = discs.map(Piece.disc) }

    /// Several separate lines of constant width painted as one area, such as a board grid.
    public init(lines: [(start: CGPoint, end: CGPoint)], width: CGFloat) {
        for line in lines {
            append([Sample(center: line.start, radius: width / 2), Sample(center: line.end, radius: width / 2)])
        }
    }

    /// The line of a figure (without its interior). Empty for text.
    public init(_ geometry: FigureGeometry) {
        let figure = geometry.figure
        switch figure.kind {
        case .stroke, .highlighter, .laser:
            let usesPressure = figure.kind == .stroke
            let samples = zip(geometry.polylines.first?.points ?? [], figure.points).map { location, point in
                Sample(
                    center: location,
                    radius: figure.style.width / 2 * (usesPressure ? Self.factor(point.pressure) : 1)
                )
            }
            append(Self.smoothed(samples))
        case .line, .arrow, .rect, .ellipse, .diamond:
            for line in geometry.polylines {
                let dashes = line.canDash ? Self.dashes(of: line, pattern: figure.style.dash) : nil
                for part in dashes ?? [line] {
                    append(
                        part.points.map { Sample(center: $0, radius: figure.style.width / 2) },
                        isClosed: part.isClosed
                    )
                }
            }
        case .text:
            break
        }
    }

    public var isEmpty: Bool { pieces.isEmpty }

    /// For a non-zero winding fill.
    public var path: CGPath {
        let path = CGMutablePath()
        for piece in pieces {
            // Every piece runs the same way round, otherwise overlaps would cancel out in a non-zero fill.
            switch piece {
            case .strip(let left, let right): path.addLines(between: left + right.reversed())
            case .disc(let disc): path.addLines(between: Self.circle(disc))
            case .polygon(let points): path.addLines(between: points)
            }
            path.closeSubpath()
        }
        return path
    }

    /// Triangle list, three points per triangle.
    public func triangles() -> [SIMD2<Float>] {
        var result: [SIMD2<Float>] = []
        func vertex(_ point: CGPoint) -> SIMD2<Float> { SIMD2(Float(point.x), Float(point.y)) }
        func addFan(_ points: [CGPoint]) {
            guard points.count > 2 else { return }
            for index in 1..<(points.count - 1) {
                result.append(vertex(points[0]))
                result.append(vertex(points[index]))
                result.append(vertex(points[index + 1]))
            }
        }
        for piece in pieces {
            switch piece {
            case .strip(let left, let right):
                for index in 1..<left.count {
                    let corners = [left[index - 1], right[index - 1], left[index], right[index]].map(vertex)
                    result.append(contentsOf: [corners[0], corners[1], corners[2], corners[1], corners[3], corners[2]])
                }
            case .disc(let disc): addFan(Self.circle(disc))
            case .polygon(let points): addFan(points)
            }
        }
        return result
    }

    // MARK: Building

    /// Light touches still leave a visible line.
    private static func factor(_ pressure: Float) -> CGFloat { 0.3 + 0.7 * CGFloat(min(max(pressure, 0), 1)) }

    /// Catmull-Rom curve through the samples, so few input points still give a round line.
    static func smoothed(_ input: [Sample]) -> [Sample] {
        var samples: [Sample] = []
        samples.reserveCapacity(input.count)
        for sample in input {
            if let last = samples.last, last.center.distance(to: sample.center) < 0.1 { continue }
            samples.append(sample)
        }
        guard samples.count > 2 else { return samples }
        var result = [samples[0]]
        result.reserveCapacity(samples.count * 3)
        for index in 0..<(samples.count - 1) {
            let from = samples[index]
            let to = samples[index + 1]
            let length = from.center.distance(to: to.center)
            let steps = min(max(Int(length / 2.5), 1), 16)
            if steps > 1 {
                let before = samples[max(index - 1, 0)].center
                let after = samples[min(index + 2, samples.count - 1)].center
                // Tangents are limited to the length of this span; long neighbors would otherwise cause loops.
                let tangentIn = limited((to.center - before) * 0.5, to: length)
                let tangentOut = limited((after - from.center) * 0.5, to: length)
                for step in 1..<steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let t2 = t * t
                    let t3 = t2 * t
                    let h00 = 2 * t3 - 3 * t2 + 1
                    let h10 = t3 - 2 * t2 + t
                    let h01 = 3 * t2 - 2 * t3
                    let h11 = t3 - t2
                    let x = h00 * from.center.x + h10 * tangentIn.dx + h01 * to.center.x + h11 * tangentOut.dx
                    let y = h00 * from.center.y + h10 * tangentIn.dy + h01 * to.center.y + h11 * tangentOut.dy
                    let radius = from.radius + (to.radius - from.radius) * t
                    result.append(Sample(center: CGPoint(x: x, y: y), radius: radius))
                }
            }
            result.append(to)
        }
        return result
    }

    private static func limited(_ vector: CGVector, to length: CGFloat) -> CGVector {
        vector.length > length ? vector * (length / vector.length) : vector
    }

    private static func dashes(of line: FigureGeometry.Polyline, pattern: [Double]) -> [FigureGeometry.Polyline]? {
        guard !pattern.isEmpty, pattern.allSatisfy({ $0 >= 0 }), pattern.reduce(0, +) >= 1 else { return nil }
        var parts: [FigureGeometry.Polyline] = []
        var current: [CGPoint] = line.points.first.map { [$0] } ?? []
        var slot = 0
        var remaining = pattern[0]
        func finish() {
            if slot % 2 == 0, !current.isEmpty {
                parts.append(.init(points: current, isClosed: false, canDash: true))
            }
        }
        let path = line.isClosed ? line.points + line.points.prefix(1) : line.points
        for (start, end) in zip(path, path.dropFirst()) {
            let length = start.distance(to: end)
            var position: CGFloat = 0
            while length - position > remaining {
                position += remaining
                let point = start.interpolated(to: end, at: position / length)
                current.append(point)
                finish()
                current = [point]
                slot += 1
                remaining = pattern[slot % pattern.count]
            }
            remaining -= length - position
            current.append(end)
        }
        finish()
        return parts
    }

    private mutating func append(_ input: [Sample], isClosed: Bool = false) {
        var samples: [Sample] = []
        samples.reserveCapacity(input.count + 1)
        for sample in input where samples.last?.center != sample.center { samples.append(sample) }
        guard samples.count > 1 else {
            if let dot = input.max(by: { $0.radius < $1.radius }) { pieces.append(.disc(dot)) }
            return
        }
        if isClosed, samples[0].center != samples[samples.count - 1].center { samples.append(samples[0]) }

        // Both ends are round caps; on a closed line they meet and form the last corner.
        pieces.append(.disc(samples[0]))
        pieces.append(.disc(samples[samples.count - 1]))

        func direction(_ index: Int) -> CGVector {
            let vector = samples[index + 1].center - samples[index].center
            return vector * (1 / vector.length)
        }
        var left: [CGPoint] = []
        var right: [CGPoint] = []
        func addEdge(_ sample: Sample, normal: CGVector) {
            left.append(sample.center + normal * sample.radius)
            right.append(sample.center + normal * -sample.radius)
        }
        var current = direction(0)
        addEdge(samples[0], normal: CGVector(dx: current.dy, dy: -current.dx))
        for index in 1..<(samples.count - 1) {
            let sample = samples[index]
            let next = direction(index)
            let turn = abs(atan2(current.cross(next), current.dot(next)))
            let shortest = min(
                samples[index - 1].center.distance(to: sample.center),
                sample.center.distance(to: samples[index + 1].center)
            )
            // On gentle bends the two edges run on. On sharp ones the inner edge would fold over, so the strip is
            // ended there and a disc fills the corner.
            if turn < 0.35, sample.radius * tan(turn / 2) < shortest / 2 {
                let sum = CGVector(dx: current.dx + next.dx, dy: current.dy + next.dy)
                let mean = sum * (1 / sum.length)
                addEdge(sample, normal: CGVector(dx: mean.dy, dy: -mean.dx))
            } else {
                addEdge(sample, normal: CGVector(dx: current.dy, dy: -current.dx))
                pieces.append(.strip(left: left, right: right))
                pieces.append(.disc(sample))
                left.removeAll(keepingCapacity: true)
                right.removeAll(keepingCapacity: true)
                addEdge(sample, normal: CGVector(dx: next.dy, dy: -next.dx))
            }
            current = next
        }
        addEdge(samples[samples.count - 1], normal: CGVector(dx: current.dy, dy: -current.dx))
        pieces.append(.strip(left: left, right: right))
    }

    private static func circle(_ disc: Sample) -> [CGPoint] {
        // Enough corners to stay within 0.05 pt of a true circle.
        let step = acos(max(1 - 0.05 / max(disc.radius, 0.05), 0))
        let count = min(max(Int((.pi / step).rounded(.up)), 8), 96)
        return (0..<count).map { index in
            let angle = CGFloat(index) / CGFloat(count) * 2 * .pi
            return CGPoint(x: disc.center.x + cos(angle) * disc.radius, y: disc.center.y + sin(angle) * disc.radius)
        }
    }
}
