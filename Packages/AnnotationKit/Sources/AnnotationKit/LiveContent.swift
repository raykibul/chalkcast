import CoreGraphics
import Foundation

/// Everything that is drawn on top of the committed figures and may change with every frame.
public struct LiveContent: Sendable, Equatable {
    /// The stroke or shape being drawn, or figures being moved or resized.
    public var figures: [Figure] = []
    /// Laser trails and fade pen strokes.
    public var transients: [TransientStroke] = []
    public var laserDot: LaserDot?
    public var selection: SelectionOverlay?
    public var eraser: EraserRing?

    public struct LaserDot: Sendable, Equatable {
        public var center: CGPoint
        public var style: Figure.Style

        public init(center: CGPoint, style: Figure.Style) {
            self.center = center
            self.style = style
        }
    }

    public struct EraserRing: Sendable, Equatable {
        public var center: CGPoint
        public var radius: CGFloat

        public init(center: CGPoint, radius: CGFloat) {
            self.center = center
            self.radius = radius
        }
    }

    public init() {}

    /// True while something changes on its own, so that frames are needed without any input.
    public func isAnimating(at time: TimeInterval) -> Bool { transients.contains { !$0.isExpired(at: time) } }
}

/// A stroke that disappears by itself and never enters the undo history.
public struct TransientStroke: Sendable, Equatable, Identifiable {
    public var id: Figure.ID { figure.id }
    /// Kind `.laser` fades point by point from its tail; kind `.stroke` (fade pen) fades as a whole.
    public var figure: Figure
    /// Seconds until a point (laser) or the finished stroke (fade pen) is gone.
    public var lifetime: TimeInterval
    /// When the pointer was lifted.
    public var endedAt: TimeInterval

    /// 1 when fresh, 0 when gone. Fade pen strokes stay solid for most of their life and fade at the end.
    public func opacity(at time: TimeInterval) -> Double {
        let left = max(endedAt + lifetime - time, 0)
        let fadeTime = min(lifetime, 0.5)
        return fadeTime > 0 ? min(left / fadeTime, 1) : 0
    }

    /// Laser only: the samples still visible, thinning towards the tail.
    public func laserSamples(at time: TimeInterval) -> [StrokeOutline.Sample] {
        guard lifetime > 0 else { return [] }
        return figure.points.compactMap { point in
            let freshness = min(1 - (time - point.timestamp) / lifetime, 1)
            guard freshness > 0 else { return nil }
            return .init(
                center: point.location.applying(figure.transform),
                radius: figure.style.width / 2 * freshness
            )
        }
    }

    public func isExpired(at time: TimeInterval) -> Bool {
        let start = figure.kind == .laser ? figure.points.last?.timestamp ?? 0 : endedAt
        return time >= start + lifetime
    }
}

public enum ResizeHandle: Sendable, Equatable, CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    /// End points of lines and arrows.
    case start, end
}

/// The frame around selected figures, the resize handles, and the rubber band while selecting by dragging.
public struct SelectionOverlay: Sendable, Equatable {
    public struct Handle: Sendable, Equatable {
        public var kind: ResizeHandle
        public var center: CGPoint
    }

    public var frames: [CGRect] = []
    public var handles: [Handle] = []
    public var rubberBand: CGRect?
}
