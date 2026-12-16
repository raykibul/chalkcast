import AnnotationKit
import CoreGraphics
import Foundation

/// The drawing instructions that both renderers share, so that they cannot drift apart.
enum PaintItem {
    /// An area in one color. Overlapping parts of the outline are painted once.
    case area(StrokeOutline, InkColor)
    /// An area in highlighter ink.
    case highlight(StrokeOutline, HighlighterInk)
    case text(Figure)
}

extension PaintItem {
    static func items(for figure: Figure, onDarkBoard: Bool) -> [PaintItem] {
        if figure.kind == .text { return [.text(figure)] }
        let geometry = FigureGeometry(figure)
        let outline = StrokeOutline(geometry)
        let color = figure.style.color.multiplyingAlpha(by: figure.style.opacity)
        if figure.kind == .highlighter, let ink = HighlighterInk(color: color, onDarkBoard: onDarkBoard) {
            return [.highlight(outline, ink)]
        }
        var items: [PaintItem] = []
        if let fill = figure.style.fill, let interior = geometry.interior {
            let fillColor = fill.multiplyingAlpha(by: figure.style.opacity)
            items.append(.area(StrokeOutline(convexPolygon: interior), fillColor))
        }
        items.append(.area(outline, color))
        return items
    }

    static func items(for background: BoardBackground, size: CGSize) -> [PaintItem] {
        let box = CGRect(origin: .zero, size: size)
        var items = [PaintItem.area(StrokeOutline(convexPolygon: box.corners), background.color)]
        let spacing = max(background.spacing, 8)
        let xs = Array(stride(from: spacing, to: size.width, by: spacing))
        let ys = Array(stride(from: spacing, to: size.height, by: spacing))
        let rows = ys.map { (start: CGPoint(x: 0, y: $0), end: CGPoint(x: size.width, y: $0)) }
        let columns = xs.map { (start: CGPoint(x: $0, y: 0), end: CGPoint(x: $0, y: size.height)) }
        switch background.pattern {
        case .plain:
            break
        case .lines:
            items.append(.area(StrokeOutline(lines: rows, width: 1), background.patternColor))
        case .grid:
            items.append(.area(StrokeOutline(lines: rows + columns, width: 1), background.patternColor))
        case .dots:
            let dots = ys.flatMap { y in xs.map { StrokeOutline.Sample(center: CGPoint(x: $0, y: y), radius: 1.5) } }
            // Dots cover less than lines, so they need a stronger color.
            items.append(.area(StrokeOutline(discs: dots), background.patternColor.multiplyingAlpha(by: 2.5)))
        }
        return items
    }

    /// Laser trails, the laser dot, selection handles and the eraser ring.
    static func overlayItems(for live: LiveContent, at time: TimeInterval) -> [PaintItem] {
        var items: [PaintItem] = []
        for trail in live.transients where trail.figure.kind == .laser {
            let samples = trail.laserSamples(at: time)
            if !samples.isEmpty { items += glow(samples, color: trail.figure.style.color) }
        }
        if let dot = live.laserDot {
            items += glow([.init(center: dot.center, radius: dot.style.width / 2 + 2)], color: dot.style.color)
        }
        if let selection = live.selection { items += self.items(for: selection) }
        if let eraser = live.eraser {
            let ring = circle(center: eraser.center, radius: eraser.radius)
            items.append(.area(closedLine(ring, width: 4), InkColor(hex: 0xFFFFFF, alpha: 0.8)))
            items.append(.area(closedLine(ring, width: 1.5), InkColor(hex: 0x333333)))
        }
        return items
    }

    /// Wide faint layers under a solid core with a bright center.
    private static func glow(_ samples: [StrokeOutline.Sample], color: InkColor) -> [PaintItem] {
        let white = InkColor(hex: 0xFFFFFF)
        let layers: [(width: CGFloat, color: InkColor)] = [
            (3.4, color.multiplyingAlpha(by: 0.12)), (2.4, color.multiplyingAlpha(by: 0.2)),
            (1.7, color.multiplyingAlpha(by: 0.35)), (1.2, color), (0.5, white.multiplyingAlpha(by: 0.85)),
        ]
        return layers.map { layer in
            let scaled = samples.map {
                StrokeOutline.Sample(center: $0.center, radius: $0.radius * layer.width)
            }
            return .area(StrokeOutline(samples: scaled, isSmooth: true), layer.color)
        }
    }

    private static func items(for selection: SelectionOverlay) -> [PaintItem] {
        let accent = InkColor(hex: 0x0A84FF)
        var items = selection.frames.map { frame in
            PaintItem.area(closedLine(frame.insetBy(dx: -2, dy: -2).corners, width: 1), accent)
        }
        if !selection.handles.isEmpty {
            func discs(_ radius: CGFloat) -> StrokeOutline {
                StrokeOutline(discs: selection.handles.map { .init(center: $0.center, radius: radius) })
            }
            items.append(.area(discs(5), accent))
            items.append(.area(discs(3.5), InkColor(hex: 0xFFFFFF)))
        }
        if let band = selection.rubberBand {
            items.append(.area(StrokeOutline(convexPolygon: band.corners), accent.multiplyingAlpha(by: 0.12)))
            items.append(.area(closedLine(band.corners, width: 1), accent))
        }
        return items
    }

    private static func closedLine(_ points: [CGPoint], width: CGFloat) -> StrokeOutline {
        StrokeOutline(samples: points.map { .init(center: $0, radius: width / 2) }, isClosed: true)
    }

    private static func circle(center: CGPoint, radius: CGFloat) -> [CGPoint] {
        (0..<48).map { step in
            let angle = CGFloat(step) / 48 * 2 * .pi
            return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
    }
}

extension CGRect {
    var corners: [CGPoint] {
        [
            CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
            CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY),
        ]
    }
}
