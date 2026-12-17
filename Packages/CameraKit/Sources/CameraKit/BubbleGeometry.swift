import CoreGraphics

public enum BubbleShape: String, CaseIterable, Sendable {
    case circle
    case roundedRect
}

public enum BubbleSize: String, CaseIterable, Sendable {
    case small
    case medium
    case large
    case extraLarge
}

public enum BubbleCorner: String, CaseIterable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// A display, as `NSScreen` describes it: global coordinates in points, y pointing up, negative origins allowed.
public struct BubbleScreen: Sendable, Equatable {
    /// `NSScreen.frame`
    public var frame: CGRect
    /// `NSScreen.visibleFrame`: the part without menu bar and Dock, where the bubble may be.
    public var visibleFrame: CGRect
    /// Height at the bottom of `visibleFrame` that a bubble in a corner leaves free, for controls that lie there.
    public var reservedBottom: CGFloat

    public init(frame: CGRect, visibleFrame: CGRect, reservedBottom: CGFloat = 0) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.reservedBottom = reservedBottom
    }
}

/// Which sides of the bubble follow the pointer during a resize.
public struct BubbleEdges: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let left = BubbleEdges(rawValue: 1)
    public static let right = BubbleEdges(rawValue: 2)
    public static let bottom = BubbleEdges(rawValue: 4)
    public static let top = BubbleEdges(rawValue: 8)
}

/// Size and position rules for the bubble window. Pure math in screen coordinates (points, y pointing up).
///
/// A circle is always square. A rounded rectangle has the 16:9 shape of the camera picture, so nothing is cropped.
/// The size limits apply to the height, which is the shorter side of both. On a narrow display the width, with the
/// corner margin on both sides, also has to fit.
public struct BubbleGeometry: Sendable, Equatable {
    public static let minimumHeight: CGFloat = 120
    /// Share of the display's full height.
    public static let maximumHeightShare: CGFloat = 2 / 3
    /// Space between a snapped bubble and the corner.
    public static let cornerMargin: CGFloat = 24
    /// A bubble dropped within this distance of a corner position jumps there.
    public static let snapDistance: CGFloat = 80
    /// How much of a bubble that may leave the screen stays on it, in each direction.
    public static let minimumVisiblePart: CGFloat = 60

    public var shape: BubbleShape
    /// Whether the bubble may be partly outside the screen, and stays exactly where it is dropped. For a removed
    /// background: the teacher is only a part of the picture then, and could not get to the border otherwise.
    public var mayLeaveScreen: Bool

    public init(shape: BubbleShape, mayLeaveScreen: Bool = false) {
        self.shape = shape
        self.mayLeaveScreen = mayLeaveScreen
    }

    /// Width divided by height.
    public var aspectRatio: CGFloat {
        switch shape {
        case .circle: 1
        case .roundedRect: 16 / 9
        }
    }

    // MARK: Size

    public func size(for size: BubbleSize, on screen: BubbleScreen) -> CGSize {
        let height: CGFloat =
            switch size {
            case .small: 140
            case .medium: 220
            case .large: 320
            case .extraLarge: 640
            }
        return self.size(height: height, on: screen)
    }

    /// The allowed size closest to `height`.
    public func size(height: CGFloat, on screen: BubbleScreen) -> CGSize {
        let height = min(max(height, Self.minimumHeight), maximumHeight(on: screen))
        return CGSize(width: height * aspectRatio, height: height)
    }

    /// Whether the smallest bubble, with the corner margin around it, has room in `area`.
    public func fits(in area: CGRect) -> Bool {
        area.width >= Self.minimumHeight * aspectRatio + 2 * Self.cornerMargin
            && area.height >= Self.minimumHeight + 2 * Self.cornerMargin
    }

    private func maximumHeight(on screen: BubbleScreen) -> CGFloat {
        let widest = screen.visibleFrame.width - 2 * Self.cornerMargin
        return max(min(screen.frame.height * Self.maximumHeightShare, widest / aspectRatio), Self.minimumHeight)
    }

    // MARK: Position

    /// Where a bubble of `size` sits in a corner.
    public func frame(size: CGSize, in corner: BubbleCorner, of screen: BubbleScreen) -> CGRect {
        let area = screen.visibleFrame.insetBy(dx: Self.cornerMargin, dy: Self.cornerMargin)
        let x =
            switch corner {
            case .topLeft, .bottomLeft: area.minX
            case .topRight, .bottomRight: area.maxX - size.width
            }
        let y =
            switch corner {
            // On a display that is too low for both, the bubble stays on the screen.
            case .bottomLeft, .bottomRight:
                min(max(area.minY, screen.visibleFrame.minY + screen.reservedBottom), area.maxY - size.height)
            case .topLeft, .topRight: area.maxY - size.height
            }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// Where a dragged bubble ends up when it is let go: in the nearest corner if it is close to one, otherwise where it
    /// was dropped, moved as little as needed to be completely visible. With `mayLeaveScreen` it does not jump, and only
    /// a part has to be visible. Returns `frame` when there are no screens.
    public func dropped(_ frame: CGRect, on screens: [BubbleScreen]) -> CGRect {
        guard let screen = screen(for: frame, in: screens) else { return frame }
        let frame = clamped(frame, to: screen)
        guard !mayLeaveScreen else { return frame }
        let corners = BubbleCorner.allCases.map { self.frame(size: frame.size, in: $0, of: screen) }
        func distance(_ corner: CGRect) -> CGFloat { hypot(corner.minX - frame.minX, corner.minY - frame.minY) }
        guard let nearest = corners.min(by: { distance($0) < distance($1) }), distance(nearest) <= Self.snapDistance
        else { return frame }
        return nearest
    }

    /// The corner the bubble sits in, if any. Useful to keep it there when its size changes.
    public func corner(of frame: CGRect, on screen: BubbleScreen) -> BubbleCorner? {
        BubbleCorner.allCases.first {
            let expected = self.frame(size: frame.size, in: $0, of: screen)
            return abs(expected.minX - frame.minX) < 1 && abs(expected.minY - frame.minY) < 1
        }
    }

    /// Shrinks the bubble if it is too large for this display, and moves it as little as possible so that it is completely
    /// visible, or partly with `mayLeaveScreen`. Use it when displays change, too.
    public func clamped(_ frame: CGRect, to screen: BubbleScreen) -> CGRect {
        var area = screen.visibleFrame
        var result = frame
        if frame.height > maximumHeight(on: screen) {
            let size = self.size(height: frame.height, on: screen)
            result = CGRect(
                origin: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                size: size
            )
        }
        if mayLeaveScreen {
            // Also over the menu bar and the Dock: that is where the border of the video is.
            area = screen.frame.insetBy(
                dx: Self.minimumVisiblePart - result.width,
                dy: Self.minimumVisiblePart - result.height
            )
        }
        result.origin.x = max(min(result.minX, area.maxX - result.width), area.minX)
        result.origin.y = max(min(result.minY, area.maxY - result.height), area.minY)
        return result
    }

    /// The display showing most of the bubble, or the closest one if it is on none.
    public func screen(for frame: CGRect, in screens: [BubbleScreen]) -> BubbleScreen? {
        func visibleArea(_ screen: BubbleScreen) -> CGFloat {
            let overlap = screen.frame.intersection(frame)
            return overlap.isNull ? 0 : overlap.width * overlap.height
        }
        func distance(_ screen: BubbleScreen) -> CGFloat {
            let x = max(screen.frame.minX - frame.midX, 0, frame.midX - screen.frame.maxX)
            let y = max(screen.frame.minY - frame.midY, 0, frame.midY - screen.frame.maxY)
            return hypot(x, y)
        }
        guard let best = screens.max(by: { visibleArea($0) < visibleArea($1) }) else { return nil }
        return visibleArea(best) > 0 ? best : screens.min { distance($0) < distance($1) }
    }

    // MARK: Changing size

    /// Applies a new size while keeping the bubble in its corner, or else around its center.
    public func resized(_ frame: CGRect, to size: CGSize, on screen: BubbleScreen) -> CGRect {
        if let corner = corner(of: frame, on: screen) { return self.frame(size: size, in: corner, of: screen) }
        let centered = CGRect(
            x: frame.midX - size.width / 2,
            y: frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        return clamped(centered, to: screen)
    }

    /// The edges a pointer at `point` would grab, or an empty set when it is not near the border.
    /// For a circle that is the outline of the circle, not of the surrounding square.
    public func edges(at point: CGPoint, in frame: CGRect, tolerance: CGFloat = 8) -> BubbleEdges {
        var edges: BubbleEdges = []
        switch shape {
        case .circle:
            let offset = CGPoint(x: point.x - frame.midX, y: point.y - frame.midY)
            let radius = min(frame.width, frame.height) / 2
            let distance = hypot(offset.x, offset.y)
            guard distance <= radius, distance >= radius - tolerance else { return [] }
            // Near an axis only one side moves; in between it is a diagonal drag.
            let diagonal = sin(CGFloat.pi / 8) * distance
            if offset.x < -diagonal { edges.insert(.left) }
            if offset.x > diagonal { edges.insert(.right) }
            if offset.y < -diagonal { edges.insert(.bottom) }
            if offset.y > diagonal { edges.insert(.top) }
        case .roundedRect:
            guard frame.contains(point) else { return [] }
            if point.x - frame.minX <= tolerance { edges.insert(.left) }
            if frame.maxX - point.x <= tolerance { edges.insert(.right) }
            if point.y - frame.minY <= tolerance { edges.insert(.bottom) }
            if frame.maxY - point.y <= tolerance { edges.insert(.top) }
        }
        return edges
    }

    /// Free resize. `start` is the frame when the drag began and `translation` the pointer movement since then.
    /// The shape keeps its proportions, the opposite side stays where it is, and growth stops at the size limits and,
    /// unless `mayLeaveScreen`, at the border of the screen.
    public func resized(
        _ start: CGRect,
        dragging edges: BubbleEdges,
        by translation: CGSize,
        on screen: BubbleScreen
    ) -> CGRect {
        var growths: [CGFloat] = []
        if edges.contains(.right) { growths.append(translation.width / aspectRatio) }
        if edges.contains(.left) { growths.append(-translation.width / aspectRatio) }
        if edges.contains(.top) { growths.append(translation.height) }
        if edges.contains(.bottom) { growths.append(-translation.height) }
        // At a corner the direction the pointer moved most in decides.
        guard let growth = growths.max(by: { abs($0) < abs($1) }) else { return start }

        // Room between the fixed side (or fixed middle) and the border of the screen.
        let area = screen.visibleFrame
        let roomX =
            if edges.contains(.right) {
                area.maxX - start.minX
            } else if edges.contains(.left) {
                start.maxX - area.minX
            } else {
                2 * min(start.midX - area.minX, area.maxX - start.midX)
            }
        let roomY =
            if edges.contains(.top) {
                area.maxY - start.minY
            } else if edges.contains(.bottom) {
                start.maxY - area.minY
            } else {
                2 * min(start.midY - area.minY, area.maxY - start.midY)
            }
        let room = mayLeaveScreen ? .infinity : min(roomX / aspectRatio, roomY)
        let size = self.size(height: min(start.height + growth, room), on: screen)

        let x =
            if edges.contains(.right) {
                start.minX
            } else if edges.contains(.left) {
                start.maxX - size.width
            } else {
                start.midX - size.width / 2
            }
        let y =
            if edges.contains(.top) {
                start.minY
            } else if edges.contains(.bottom) {
                start.maxY - size.height
            } else {
                start.midY - size.height / 2
            }
        return clamped(CGRect(origin: CGPoint(x: x, y: y), size: size), to: screen)
    }
}
