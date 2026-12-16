import CoreGraphics
import Testing

@testable import AnnotationKit

@MainActor @Suite struct HitTests {
    func hit(_ figure: Figure, _ location: CGPoint) -> Bool {
        let document = CanvasDocument(canvas: CanvasModel(figures: [figure]))
        return HitTester.figure(at: location, in: document, tolerance: 4) != nil
    }

    @Test(arguments: [Figure.Kind.rect, .ellipse, .diamond])
    func hollowShapesAreHitOnTheOutlineOnly(kind: Figure.Kind) {
        let corners = [point(0, 0), point(100, 100)]
        #expect(hit(makeFigure(kind, corners), point(50, 0)))
        #expect(!hit(makeFigure(kind, corners), point(50, 50)))
        #expect(hit(makeFigure(kind, corners, fill: .blue), point(50, 50)))
    }

    @Test func boxCornersOfRoundShapesAreEmpty() {
        #expect(!hit(makeFigure(.ellipse, [point(0, 0), point(100, 100)], fill: .blue), point(2, 2)))
        #expect(!hit(makeFigure(.line, [point(0, 0), point(100, 100)]), point(90, 10)))
    }

    @Test func reachIsHalfTheWidthPlusTolerance() {
        let stroke = makeFigure(.stroke, [point(0, 0), point(100, 0)], width: 10)
        #expect(hit(stroke, point(50, 8.9)))
        #expect(!hit(stroke, point(50, 9.1)))
    }

    @Test func dotsAndTextCanBeHit() {
        #expect(hit(makeFigure(.stroke, [point(5, 5)]), point(7, 5)))
        #expect(hit(makeFigure(.text, [point(0, 0)], text: "Hello"), point(20, 14)))
    }

    @Test func transformIsRespected() {
        let moved = makeFigure(.rect, [point(0, 0), point(10, 10)]).moved(by: CGVector(dx: 200, dy: 0))
        #expect(hit(moved, point(200, 5)))
        #expect(!hit(moved, point(0, 5)))
    }

    @Test func topmostFigureWins() {
        let figures = [makeFigure(.line, [.zero, point(50, 0)]), makeFigure(.line, [.zero, point(50, 0)])]
        let document = CanvasDocument(canvas: CanvasModel(figures: figures))
        #expect(HitTester.figure(at: point(20, 0), in: document)?.id == figures[1].id)
    }

    @Test func fastMovesSkipNothing() {
        let document = CanvasDocument(canvas: CanvasModel(figures: [makeFigure(.line, [point(50, -9), point(50, 9)])]))
        let touched = HitTester.figures(touchedFrom: point(0, 0), to: point(100, 0), in: document, tolerance: 1)
        #expect(touched.count == 1)
    }
}

@Suite struct StrokeTests {
    @Test func smootherIgnoresJitterAndFollows() {
        var smoother = StrokeSmoother(start: StrokePoint(location: .zero), radius: 2)
        #expect(smoother.add(StrokePoint(location: point(1, 1))) == nil)
        #expect(smoother.add(StrokePoint(location: point(12, 0)))?.location == point(10, 0))
    }

    @Test func outlineCoversTheLineWithoutHoles() {
        // A tight zigzag with a wide brush: the hardest case for edges that fold over.
        let samples = (0..<40).map { step in
            StrokeOutline.Sample(center: point(CGFloat(step) * 4, step % 2 == 0 ? 0 : 15), radius: 12)
        }
        let path = StrokeOutline(samples: samples).path
        for (start, end) in zip(samples, samples.dropFirst()) {
            for offset in stride(from: CGFloat(-11), through: 11, by: 2) {
                let middle = start.center.interpolated(to: end.center, at: 0.5)
                let direction = end.center - start.center
                let normal = CGVector(dx: direction.dy, dy: -direction.dx) * (offset / direction.length)
                #expect(path.contains(middle + normal, using: .winding))
            }
        }
    }

    @Test func trianglesCoverTheSameBoxAsThePath() {
        let figure = makeFigure(.stroke, [point(0, 0), point(30, 40), point(80, 10), point(90, 90)], width: 9)
        let outline = StrokeOutline(FigureGeometry(figure))
        let corners = outline.triangles().map { point(CGFloat($0.x), CGFloat($0.y)) }
        let box = CGRect(around: corners)
        let pathBox = outline.path.boundingBoxOfPath
        #expect(abs(box.minX - pathBox.minX) < 0.01 && abs(box.maxX - pathBox.maxX) < 0.01)
        #expect(abs(box.minY - pathBox.minY) < 0.01 && abs(box.maxY - pathBox.maxY) < 0.01)
    }

    @Test func pressureChangesTheWidth() {
        func height(_ pressure: Float) -> CGFloat {
            var figure = makeFigure(.stroke, [point(0, 0), point(50, 0)], width: 10)
            for index in figure.points.indices { figure.points[index].pressure = pressure }
            return StrokeOutline(FigureGeometry(figure)).path.boundingBoxOfPath.height
        }
        #expect(abs(height(1) - 10) < 0.2)
        #expect(height(0.2) < 6)
        #expect(height(0) > 1)
    }

    @Test func dashesLeaveGaps() {
        var figure = makeFigure(.line, [point(0, 0), point(100, 0)], width: 2)
        figure.style.dash = [10, 10]
        let path = StrokeOutline(FigureGeometry(figure)).path
        #expect(path.contains(point(5, 0), using: .winding))
        #expect(!path.contains(point(15, 0), using: .winding))
        #expect(path.contains(point(25, 0), using: .winding))
    }

    @Test func repeatedPointsAreHarmless() {
        let figure = makeFigure(.stroke, [point(5, 5), point(5, 5), point(5, 5)])
        let box = StrokeOutline(FigureGeometry(figure)).path.boundingBoxOfPath
        #expect(abs(box.width - 4) < 0.2)
    }
}
