import CoreGraphics
import Foundation

@testable import AnnotationKit

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func makeFigure(
    _ kind: Figure.Kind,
    _ points: [CGPoint],
    width: Double = 4,
    fill: InkColor? = nil,
    text: String? = nil
) -> Figure {
    Figure(
        kind: kind,
        style: .init(color: .red, width: width, fill: fill),
        points: points.map { StrokePoint(location: $0) },
        text: text
    )
}

extension ToolController {
    /// Presses at the first point, moves through the rest and releases at the last.
    func drag(_ points: CGPoint..., modifiers: InputModifiers = [], from time: TimeInterval = 0) {
        func input(_ index: Int) -> PointerInput {
            PointerInput(location: points[index], timestamp: time + Double(index) * 0.01, modifiers: modifiers)
        }
        pointerDown(input(0))
        for index in points.indices.dropFirst() { pointerMoved(input(index)) }
        pointerUp(input(points.count - 1))
    }

    func click(_ location: CGPoint, modifiers: InputModifiers = [], count: Int = 1) {
        let input = PointerInput(location: location, timestamp: 0, modifiers: modifiers, clickCount: count)
        pointerDown(input)
        pointerUp(input)
    }
}
