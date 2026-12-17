import CoreGraphics
import Testing

@testable import CameraKit

private let main = BubbleScreen(
    frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
    visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 806)
)
/// Left of and below the main display.
private let second = BubbleScreen(
    frame: CGRect(x: -1920, y: -300, width: 1920, height: 1080),
    visibleFrame: CGRect(x: -1920, y: -300, width: 1920, height: 1056)
)

private func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) < 0.01 && abs(a.minY - b.minY) < 0.01 && abs(a.width - b.width) < 0.01
        && abs(a.height - b.height) < 0.01
}

struct BubbleGeometryTests {
    let circle = BubbleGeometry(shape: .circle)
    let rect = BubbleGeometry(shape: .roundedRect)

    @Test func presetSizesGrowAndKeepTheShape() {
        let heights = [BubbleSize.small, .medium, .large, .extraLarge].map { circle.size(for: $0, on: main).height }
        #expect(heights == heights.sorted() && Set(heights).count == 4)
        for size in BubbleSize.allCases {
            let square = circle.size(for: size, on: main)
            #expect(square.width == square.height)
            let wide = rect.size(for: size, on: main)
            #expect(abs(wide.width / wide.height - 16 / 9) < 0.001)
        }
    }

    /// On a 14-inch MacBook Pro and on a 27-inch display, in both shapes.
    @Test(arguments: [CGSize(width: 1512, height: 982), CGSize(width: 2560, height: 1440)])
    func extraLargeIsTwiceAsLargeAsLarge(display: CGSize) {
        let frame = CGRect(origin: .zero, size: display)
        let visible = CGRect(x: 0, y: 0, width: display.width, height: display.height - 33)
        let screen = BubbleScreen(frame: frame, visibleFrame: visible, reservedBottom: 64)
        for geometry in [circle, rect] {
            let size = geometry.size(for: .extraLarge, on: screen)
            #expect(size.height == 2 * geometry.size(for: .large, on: screen).height)
            for corner in BubbleCorner.allCases {
                #expect(visible.contains(geometry.frame(size: size, in: corner, of: screen)))
            }
        }
    }

    @Test func sizeLimits() {
        #expect(circle.size(height: 10, on: main).height == 120)
        // Two thirds of the whole display, not of the part without menu bar and Dock.
        #expect(circle.size(height: 5000, on: main).height == 600)
        let tiny = BubbleScreen(
            frame: CGRect(x: 0, y: 0, width: 320, height: 170),
            visibleFrame: CGRect(x: 0, y: 0, width: 320, height: 170)
        )
        #expect(circle.size(for: .large, on: tiny).height == 120)
    }

    @Test(arguments: [
        (BubbleCorner.topLeft, CGPoint(x: -1896, y: 632)), (.topRight, CGPoint(x: -124, y: 632)),
        (.bottomLeft, CGPoint(x: -1896, y: -276)), (.bottomRight, CGPoint(x: -124, y: -276)),
    ])
    func cornersKeepTheMarginOnADisplayWithNegativeOrigin(corner: BubbleCorner, origin: CGPoint) {
        let size = CGSize(width: 100, height: 100)
        let frame = circle.frame(size: size, in: corner, of: second)
        #expect(frame == CGRect(origin: origin, size: size))
        #expect(circle.corner(of: frame, on: second) == corner)
        let nearby = frame.offsetBy(dx: 30, dy: -30)
        #expect(circle.dropped(nearby, on: [main, second]) == frame)
    }

    @Test(arguments: BubbleSize.allCases)
    func theBottomCornersStayAboveReservedSpace(size: BubbleSize) {
        var screen = main
        screen.reservedBottom = 64
        for corner in [BubbleCorner.bottomLeft, .bottomRight] {
            let frame = rect.frame(size: rect.size(for: size, on: screen), in: corner, of: screen)
            #expect(abs(frame.minY - 70 - 64) < 0.01)
            #expect(rect.corner(of: frame, on: screen) == corner)
        }
        let top = rect.size(for: size, on: screen)
        #expect(rect.frame(size: top, in: .topLeft, of: screen) == rect.frame(size: top, in: .topLeft, of: main))
        screen.reservedBottom = 5000
        #expect(screen.visibleFrame.contains(rect.frame(size: top, in: .bottomLeft, of: screen)))
    }

    @Test func whetherTheSmallestBubbleFits() {
        #expect(circle.fits(in: CGRect(x: 0, y: 0, width: 168, height: 168)))
        #expect(!circle.fits(in: CGRect(x: 0, y: 0, width: 168, height: 160)))
        #expect(!rect.fits(in: CGRect(x: 0, y: 0, width: 168, height: 168)))
    }

    @Test func aBubbleTooLargeForItsNewDisplayShrinks() {
        let large = BubbleScreen(
            frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 1440, y: 0, width: 2560, height: 1415)
        )
        let size = circle.size(height: 720, on: large)
        #expect(size.height == 720)
        let dropped = circle.dropped(CGRect(origin: CGPoint(x: 400, y: 100), size: size), on: [main, large])
        #expect(dropped == CGRect(x: 460, y: 160, width: 600, height: 600))
        #expect(circle.clamped(CGRect(origin: CGPoint(x: 5000, y: 100), size: size), to: main).height == 600)
    }

    @Test func aWideBubbleFitsANarrowDisplay() {
        let portrait = BubbleScreen(
            frame: CGRect(x: 0, y: 0, width: 1080, height: 1920),
            visibleFrame: CGRect(x: 0, y: 0, width: 1080, height: 1895)
        )
        let size = rect.size(height: 5000, on: portrait)
        #expect(abs(size.width - 1032) < 0.01 && abs(size.width / size.height - 16 / 9) < 0.001)
        for corner in BubbleCorner.allCases {
            #expect(portrait.visibleFrame.contains(rect.frame(size: size, in: corner, of: portrait)))
        }
        #expect(circle.size(height: 5000, on: portrait).height == 1032)
    }

    @Test func droppingInTheMiddleDoesNotSnap() {
        let frame = CGRect(x: 600, y: 400, width: 200, height: 200)
        #expect(circle.dropped(frame, on: [main, second]) == frame)
    }

    @Test func droppingHalfOutsideMovesBackInside() {
        let frame = CGRect(x: 1400, y: 400, width: 200, height: 200)
        #expect(circle.dropped(frame, on: [main, second]) == CGRect(x: 1240, y: 400, width: 200, height: 200))
    }

    @Test func aFreeBubbleStaysWhereItIsDroppedAsLongAsAPartIsVisible() {
        let free = BubbleGeometry(shape: .roundedRect, mayLeaveScreen: true)
        let size = free.size(for: .extraLarge, on: second)
        // Half outside at the right, or behind the Dock, or close to a corner: nothing pulls it back.
        for origin in [
            CGPoint(x: -size.width / 2, y: -100), CGPoint(x: -1500, y: -300 - size.height / 2),
            CGPoint(x: -1900, y: -280),
        ] {
            let frame = CGRect(origin: origin, size: size)
            #expect(free.dropped(frame, on: [second]) == frame)
        }
        for direction in [CGPoint(x: 1, y: 1), CGPoint(x: -1, y: -1), CGPoint(x: 1, y: -1)] {
            let far = CGRect(origin: CGPoint(x: direction.x * 9000, y: direction.y * 9000), size: size)
            let part = free.dropped(far, on: [second]).intersection(second.frame)
            #expect(abs(part.width - 60) < 0.01 && abs(part.height - 60) < 0.01)
        }
    }

    @Test func aFreeBubbleIsResizedAcrossTheBorder() {
        let free = BubbleGeometry(shape: .circle, mayLeaveScreen: true)
        let start = CGRect(x: 1300, y: 300, width: 300, height: 300)
        let bigger = free.resized(start, dragging: [.left, .top], by: CGSize(width: -100, height: 0), on: main)
        #expect(bigger == CGRect(x: 1200, y: 300, width: 400, height: 400))
    }

    @Test func theDisplayShowingMostOfTheBubbleWins() {
        #expect(circle.screen(for: CGRect(x: -150, y: 300, width: 200, height: 200), in: [main, second]) == second)
        #expect(circle.screen(for: CGRect(x: -50, y: 300, width: 200, height: 200), in: [main, second]) == main)
        #expect(circle.screen(for: .zero, in: []) == nil)
        #expect(
            circle.dropped(CGRect(x: 1, y: 2, width: 3, height: 4), on: []) == CGRect(x: 1, y: 2, width: 3, height: 4)
        )
    }

    @Test func aBubbleOnAnUnpluggedDisplayMovesToTheClosestOne() {
        let lost = CGRect(x: 5000, y: 300, width: 200, height: 200)
        #expect(circle.dropped(lost, on: [second, main]) == CGRect(x: 1240, y: 300, width: 200, height: 200))
    }

    @Test func changingSizeStaysInTheCorner() {
        let small = circle.frame(size: CGSize(width: 140, height: 140), in: .bottomRight, of: second)
        let size = circle.size(for: .large, on: second)
        #expect(circle.resized(small, to: size, on: second) == circle.frame(size: size, in: .bottomRight, of: second))
        let free = circle.resized(
            CGRect(x: 500, y: 400, width: 100, height: 100),
            to: CGSize(width: 200, height: 200),
            on: main
        )
        #expect(free == CGRect(x: 450, y: 350, width: 200, height: 200))
    }

    @Test func freeResizeKeepsTheOppositeCornerAndTheProportions() {
        let start = CGRect(x: 400, y: 300, width: 320, height: 180)
        let bigger = rect.resized(start, dragging: [.left, .top], by: CGSize(width: -160, height: 10), on: main)
        #expect(isClose(bigger, CGRect(x: 240, y: 300, width: 480, height: 270)))
        let smaller = rect.resized(start, dragging: .right, by: CGSize(width: -5000, height: 0), on: main)
        #expect(smaller.height == 120)
        #expect(smaller.minX == 400 && abs(smaller.midY - start.midY) < 0.01)
        #expect(rect.resized(start, dragging: [], by: CGSize(width: 50, height: 50), on: main) == start)
    }

    @Test func freeResizeStopsAtTheLimitAndTheScreenBorder() {
        let start = CGRect(x: 600, y: 100, width: 200, height: 200)
        let huge = circle.resized(start, dragging: [.right, .top], by: CGSize(width: 2000, height: 0), on: main)
        #expect(huge == CGRect(x: 600, y: 100, width: 600, height: 600))
        let atBorder = CGRect(x: 1140, y: 300, width: 200, height: 200)
        let stopped = circle.resized(atBorder, dragging: [.right, .top], by: CGSize(width: 2000, height: 0), on: main)
        #expect(stopped == CGRect(x: 1140, y: 300, width: 300, height: 300))
    }

    @Test func grabbingEdges() {
        let frame = CGRect(x: -500, y: -200, width: 200, height: 200)
        #expect(circle.edges(at: CGPoint(x: -302, y: -100), in: frame) == .right)
        #expect(circle.edges(at: CGPoint(x: -400, y: -198), in: frame) == .bottom)
        #expect(circle.edges(at: CGPoint(x: -400 + 69, y: -100 + 69), in: frame) == [.right, .top])
        #expect(circle.edges(at: CGPoint(x: -400, y: -100), in: frame) == [])
        // The corner of the square is outside the circle but a corner of the rectangle.
        #expect(circle.edges(at: CGPoint(x: -499, y: -199), in: frame) == [])
        #expect(rect.edges(at: CGPoint(x: -499, y: -199), in: frame) == [.left, .bottom])
        #expect(rect.edges(at: CGPoint(x: -400, y: -100), in: frame) == [])
    }
}
