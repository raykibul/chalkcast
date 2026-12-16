import CoreGraphics

extension Figure {
    /// The handles shown when the figure is the only one selected.
    func resizeHandles(contentBox box: CGRect) -> [SelectionOverlay.Handle] {
        func handle(_ kind: ResizeHandle, _ x: CGFloat, _ y: CGFloat) -> SelectionOverlay.Handle {
            .init(kind: kind, center: CGPoint(x: x, y: y))
        }
        let corners = [
            handle(.topLeft, box.minX, box.minY), handle(.topRight, box.maxX, box.minY),
            handle(.bottomRight, box.maxX, box.maxY), handle(.bottomLeft, box.minX, box.maxY),
        ]
        switch kind {
        case .stroke, .highlighter, .laser:
            return []
        case .line, .arrow:
            guard let first = points.first?.location, let last = points.last?.location else { return [] }
            return [
                .init(kind: .start, center: first.applying(transform)),
                .init(kind: .end, center: last.applying(transform)),
            ]
        case .text:
            return corners
        case .rect, .ellipse, .diamond:
            return corners + [
                handle(.top, box.midX, box.minY), handle(.right, box.maxX, box.midY),
                handle(.bottom, box.midX, box.maxY), handle(.left, box.minX, box.midY),
            ]
        }
    }

    /// The figure after dragging one of its handles to a point.
    func resized(_ handle: ResizeHandle, to target: CGPoint, contentBox box: CGRect, constrained: Bool) -> Figure {
        switch handle {
        case .start, .end: return movingEnd(handle, to: target, constrained: constrained)
        default: break
        }
        let movesLeft = [.topLeft, .left, .bottomLeft].contains(handle)
        let movesTop = [.topLeft, .top, .topRight].contains(handle)
        let movesHorizontally = handle != .top && handle != .bottom
        let movesVertically = handle != .left && handle != .right
        // The corner (or edge) opposite to the handle stays where it is.
        let fixed = CGPoint(x: movesLeft ? box.maxX : box.minX, y: movesTop ? box.maxY : box.minY)
        let dragged = CGPoint(x: movesLeft ? box.minX : box.maxX, y: movesTop ? box.minY : box.maxY)
        let old = dragged - fixed
        var new = CGVector(
            dx: movesHorizontally ? target.x - fixed.x : old.dx,
            dy: movesVertically ? target.y - fixed.y : old.dy
        )

        if kind == .text {
            guard old.length > 0 else { return self }
            let wanted = max(new.dx / old.dx, new.dy / old.dy)
            // Between a readable minimum and a size that still fits a texture.
            let fontSize = textPlacement.fontSize
            let scale = min(max(wanted, 8 / fontSize), 400 / fontSize)
            var copy = self
            copy.transform =
                transform
                .concatenating(CGAffineTransform(translationX: -fixed.x, y: -fixed.y))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: fixed.x, y: fixed.y))
            return copy
        }

        if constrained, movesHorizontally, movesVertically, old.dx != 0, old.dy != 0 {
            let scale = max(abs(new.dx / old.dx), abs(new.dy / old.dy))
            new.dx = abs(old.dx) * scale * (new.dx < 0 ? -1 : 1)
            new.dy = abs(old.dy) * scale * (new.dy < 0 ? -1 : 1)
        }
        return replacingEnds(fixed, fixed + new)
    }

    private func movingEnd(_ handle: ResizeHandle, to target: CGPoint, constrained: Bool) -> Figure {
        guard let first = points.first?.location, let last = points.last?.location else { return self }
        let start = first.applying(transform)
        let end = last.applying(transform)
        let fixed = handle == .start ? end : start
        let moved = constrained ? Self.snappedTo45Degrees(target, from: fixed) : target
        return handle == .start ? replacingEnds(moved, end) : replacingEnds(start, moved)
    }

    private func replacingEnds(_ start: CGPoint, _ end: CGPoint) -> Figure {
        var copy = self
        copy.transform = .identity
        copy.points = [
            StrokePoint(location: start, timestamp: points.first?.timestamp ?? 0),
            StrokePoint(location: end, timestamp: points.last?.timestamp ?? 0),
        ]
        return copy
    }

    /// The second point of a new shape, with the Shift constraint: square, circle or 45° steps.
    static func shapeEnd(for kind: Kind, from start: CGPoint, to point: CGPoint, constrained: Bool) -> CGPoint {
        guard constrained else { return point }
        if kind == .line || kind == .arrow { return snappedTo45Degrees(point, from: start) }
        let offset = point - start
        let side = max(abs(offset.dx), abs(offset.dy))
        return start + CGVector(dx: offset.dx < 0 ? -side : side, dy: offset.dy < 0 ? -side : side)
    }

    private static func snappedTo45Degrees(_ point: CGPoint, from start: CGPoint) -> CGPoint {
        let offset = point - start
        let angle = (atan2(offset.dy, offset.dx) / (.pi / 4)).rounded() * (.pi / 4)
        let direction = CGVector(dx: cos(angle), dy: sin(angle))
        // The projection keeps the end as close to the pointer as the angle allows.
        return start + direction * offset.dot(direction)
    }
}
