import CoreGraphics
import Foundation

/// One drawn object. A value type, so undo history never changes behind its own back.
///
/// Coordinates are in points with the origin at the **top left** of the canvas and y growing downwards
/// (a flipped `NSView`), so drawings stay attached to the top-left corner when a window changes size.
public struct Figure: Identifiable, Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case stroke, highlighter, line, arrow, rect, ellipse, diamond, text, laser
    }

    public struct Style: Codable, Sendable, Equatable {
        public var color: InkColor
        /// Line width in points. Text derives its font size from it, see `fontSize`.
        public var width: Double
        public var opacity: Double
        /// Alternating on/off lengths in points; empty means solid. Applies to shapes only.
        public var dash: [Double]
        /// Interior color of rectangles, ellipses and diamonds; nil leaves them hollow.
        public var fill: InkColor?

        public init(
            color: InkColor,
            width: Double,
            opacity: Double = 1,
            dash: [Double] = [],
            fill: InkColor? = nil
        ) {
            self.color = color
            self.width = width
            self.opacity = opacity
            self.dash = dash
            self.fill = fill
        }

        /// Font size for text figures: 20, 28, 44 and 68 pt for the four width presets.
        public var fontSize: Double { 12 + width * 4 }
    }

    public let id: UUID
    public var kind: Kind
    public var style: Style
    /// The path for strokes, the two defining corners or end points for shapes, the top-left corner for text.
    public var points: [StrokePoint]
    public var text: String?
    /// Maps `points` to canvas coordinates. Moving changes the translation; resizing text changes the scale.
    /// Line width is not scaled.
    public var transform: CGAffineTransform
    /// Seconds on the `NSEvent.timestamp` clock (system uptime), so only meaningful while the app runs.
    public var createdAt: TimeInterval

    public init(
        id: UUID = UUID(),
        kind: Kind,
        style: Style,
        points: [StrokePoint],
        text: String? = nil,
        transform: CGAffineTransform = .identity,
        createdAt: TimeInterval = 0
    ) {
        self.id = id
        self.kind = kind
        self.style = style
        self.points = points
        self.text = text
        self.transform = transform
        self.createdAt = createdAt
    }

    /// Strokes can only be moved; everything else can also be resized.
    public var isResizable: Bool {
        switch kind {
        case .stroke, .highlighter, .laser: false
        case .line, .arrow, .rect, .ellipse, .diamond, .text: true
        }
    }

    public func moved(by offset: CGVector) -> Figure {
        var copy = self
        copy.transform = transform.concatenating(CGAffineTransform(translationX: offset.dx, y: offset.dy))
        return copy
    }

    /// Where a text figure starts (top left) and its real font size, after `transform`.
    public var textPlacement: (origin: CGPoint, fontSize: Double) {
        let origin = (points.first?.location ?? .zero).applying(transform)
        return (origin, style.fontSize * hypot(transform.a, transform.b))
    }
}

public struct StrokePoint: Codable, Sendable, Equatable {
    public var location: CGPoint
    /// 0...1; 1 for mouse and trackpad.
    public var pressure: Float
    public var timestamp: TimeInterval

    public init(location: CGPoint, pressure: Float = 1, timestamp: TimeInterval = 0) {
        self.location = location
        self.pressure = pressure
        self.timestamp = timestamp
    }
}

/// The drawings of one display or one whiteboard page. Array order is z-order, bottom first.
public struct CanvasModel: Codable, Sendable, Equatable {
    public var figures: [Figure]

    public init(figures: [Figure] = []) { self.figures = figures }

    public func index(of id: Figure.ID) -> Int? { figures.firstIndex { $0.id == id } }
}
