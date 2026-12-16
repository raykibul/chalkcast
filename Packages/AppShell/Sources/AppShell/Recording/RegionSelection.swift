import CoreGraphics

/// The rectangle being chosen on one display, in points with the origin at the top left.
struct RegionSelection: Equatable {
    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        /// Position on the rectangle, from 0 to 1 in each direction.
        var unit: CGPoint {
            switch self {
            case .topLeft: CGPoint(x: 0, y: 0)
            case .top: CGPoint(x: 0.5, y: 0)
            case .topRight: CGPoint(x: 1, y: 0)
            case .right: CGPoint(x: 1, y: 0.5)
            case .bottomRight: CGPoint(x: 1, y: 1)
            case .bottom: CGPoint(x: 0.5, y: 1)
            case .bottomLeft: CGPoint(x: 0, y: 1)
            case .left: CGPoint(x: 0, y: 0.5)
            }
        }
    }

    enum Part: Equatable {
        case handle(Handle)
        case inside
        case outside
    }

    private struct Drag: Equatable {
        var part: Part
        var start: CGPoint
        var original: CGRect?
    }

    /// Smaller regions are unreadable in a video and usually a slip of the mouse.
    static let minimumSide: CGFloat = 64
    private static let handleReach: CGFloat = 10

    let bounds: CGSize
    private(set) var rect: CGRect?
    private var drag: Drag?

    init(bounds: CGSize, rect: CGRect? = nil) {
        self.bounds = bounds
        let area = CGRect(origin: .zero, size: bounds)
        if let rect, rect.width >= Self.minimumSide, rect.height >= Self.minimumSide, area.contains(rect) {
            self.rect = rect
        }
    }

    var isDragging: Bool { drag != nil }

    static func center(of handle: Handle, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + handle.unit.x * rect.width, y: rect.minY + handle.unit.y * rect.height)
    }

    func part(at point: CGPoint) -> Part {
        guard let rect else { return .outside }
        let near = Handle.allCases.min { distance($0, rect, point) < distance($1, rect, point) }
        if let near, distance(near, rect, point) <= Self.handleReach { return .handle(near) }
        return rect.contains(point) ? .inside : .outside
    }

    private func distance(_ handle: Handle, _ rect: CGRect, _ point: CGPoint) -> CGFloat {
        let center = Self.center(of: handle, in: rect)
        return hypot(center.x - point.x, center.y - point.y)
    }

    // MARK: Dragging

    mutating func beginDrag(at point: CGPoint) { drag = Drag(part: part(at: point), start: point, original: rect) }

    mutating func continueDrag(to point: CGPoint) {
        guard let drag else { return }
        let point = CGPoint(x: clamp(point.x, 0, bounds.width), y: clamp(point.y, 0, bounds.height))
        switch (drag.part, drag.original) {
        case (.inside, let original?):
            let x = clamp(original.minX + point.x - drag.start.x, 0, bounds.width - original.width)
            let y = clamp(original.minY + point.y - drag.start.y, 0, bounds.height - original.height)
            rect = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: original.size)
        case (.handle(let handle), let original?):
            rect = resized(original, handle, by: CGSize(width: point.x - drag.start.x, height: point.y - drag.start.y))
        default:
            rect =
                CGRect(
                    x: min(drag.start.x, point.x),
                    y: min(drag.start.y, point.y),
                    width: abs(point.x - drag.start.x),
                    height: abs(point.y - drag.start.y)
                ).integral
        }
    }

    /// Ends the drag. A new rectangle that is too small was a slip: the one before comes back.
    mutating func endDrag() {
        if let drag, let rect, rect.width < Self.minimumSide || rect.height < Self.minimumSide {
            self.rect = drag.original
        }
        drag = nil
    }

    private func resized(_ rect: CGRect, _ handle: Handle, by change: CGSize) -> CGRect {
        var (left, right, top, bottom) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
        let side = Self.minimumSide
        if handle.unit.x == 0 { left = clamp(left + change.width, 0, right - side) }
        if handle.unit.x == 1 { right = clamp(right + change.width, left + side, bounds.width) }
        if handle.unit.y == 0 { top = clamp(top + change.height, 0, bottom - side) }
        if handle.unit.y == 1 { bottom = clamp(bottom + change.height, top + side, bounds.height) }
        return CGRect(
            x: left.rounded(),
            y: top.rounded(),
            width: (right - left).rounded(),
            height: (bottom - top).rounded()
        )
    }

    // MARK: Keyboard

    /// Moves the rectangle, or its bottom right corner when `resizing`.
    mutating func nudge(x: CGFloat, y: CGFloat, resizing: Bool = false) {
        guard let rect else { return }
        if resizing {
            self.rect = resized(rect, .bottomRight, by: CGSize(width: x, height: y))
        } else {
            self.rect = rect.offsetBy(
                dx: clamp(x, -rect.minX, bounds.width - rect.maxX),
                dy: clamp(y, -rect.minY, bounds.height - rect.maxY)
            )
        }
    }

    /// Starts with a rectangle in the middle, for choosing without a mouse.
    mutating func selectMiddle() {
        let size = CGSize(width: (bounds.width * 0.6).rounded(), height: (bounds.height * 0.6).rounded())
        rect = CGRect(
            origin: CGPoint(
                x: ((bounds.width - size.width) / 2).rounded(),
                y: ((bounds.height - size.height) / 2).rounded()
            ),
            size: size
        )
    }

    mutating func clear() {
        rect = nil
        drag = nil
    }

    private func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(value, low), high) }
}
