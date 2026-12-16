import AnnotationKit
import CoreGraphics
import Foundation

@testable import AnnotationRender

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func makeFigure(
    _ kind: Figure.Kind,
    _ points: [CGPoint],
    color: InkColor = .red,
    width: Double = 4,
    opacity: Double = 1,
    dash: [Double] = [],
    fill: InkColor? = nil,
    text: String? = nil
) -> Figure {
    Figure(
        kind: kind,
        style: .init(color: color, width: width, opacity: opacity, dash: dash, fill: fill),
        points: points.map { StrokePoint(location: $0) },
        text: text
    )
}

/// The moment at which sample scenes are drawn.
let sampleTime: TimeInterval = 100

enum SampleScene: String, CaseIterable {
    case strokes, shapes, text, board, darkBoard, live

    static let viewport = CanvasViewport(size: CGSize(width: 240, height: 160), scale: 2)

    @MainActor var scene: CanvasScene {
        switch self {
        case .strokes: CanvasScene(figures: Self.strokeFigures)
        case .shapes: CanvasScene(figures: Self.shapeFigures)
        case .text: CanvasScene(figures: Self.textFigures)
        case .board:
            CanvasScene(figures: Self.strokeFigures, background: BoardBackground(pattern: .grid, spacing: 20))
        case .darkBoard:
            CanvasScene(
                figures: Self.strokeFigures,
                background: BoardBackground(board: .green, pattern: .dots, spacing: 20)
            )
        case .live: Self.liveScene
        }
    }

    private static var strokeFigures: [Figure] {
        var wave = makeFigure(
            .stroke,
            (0...12).map { point(15 + CGFloat($0) * 17, 40 + 25 * sin(CGFloat($0))) },
            width: 8
        )
        for index in wave.points.indices { wave.points[index].pressure = Float(index) / 12 }
        let loop = (0...20).map { step in
            let angle = CGFloat(step) / 20 * 3 * .pi
            return point(60 + 35 * cos(angle), 115 + 25 * sin(angle))
        }
        return [
            wave,
            makeFigure(.stroke, loop, color: .blue, width: 10, opacity: 0.5),
            makeFigure(.stroke, [point(130, 95), point(225, 95)], color: .black, width: 6),
            makeFigure(.highlighter, [point(120, 90), point(230, 100)], color: .yellow, width: 20, opacity: 0.4),
            makeFigure(
                .highlighter,
                [point(140, 120), point(220, 145), point(140, 140)],
                color: InkColor(hex: 0xFF66AA),
                width: 14,
                opacity: 0.5
            ),
            makeFigure(.stroke, [point(225, 20)], color: .green, width: 14),
        ]
    }

    private static var shapeFigures: [Figure] {
        [
            makeFigure(.rect, [point(10, 10), point(70, 60)], fill: InkColor(hex: 0x1E88E5, alpha: 0.4)),
            makeFigure(.ellipse, [point(85, 10), point(155, 60)], color: .green),
            makeFigure(.diamond, [point(170, 10), point(230, 60)], color: .blue, width: 2),
            makeFigure(.arrow, [point(15, 145), point(85, 80)], width: 6),
            makeFigure(.line, [point(100, 80), point(160, 145)], color: .black, dash: [10, 8]),
            makeFigure(.rect, [point(175, 80), point(230, 145)], color: .black, width: 2, dash: [6, 5]),
            makeFigure(.rect, [point(0, 0), point(20, 20)], color: .green, width: 2).rotated(
                by: 0.5,
                to: point(125, 70)
            ),
        ]
    }

    private static var textFigures: [Figure] {
        [
            makeFigure(.text, [point(10, 8)], width: 2, text: "Grade 7: area = π r²"),
            makeFigure(.text, [point(10.3, 40.7)], color: .blue, width: 4, text: "Two\nlines"),
            makeFigure(.text, [point(0, 0)], color: .black, width: 2, opacity: 0.5, text: "Big").scaled(
                3,
                to: point(120, 60)
            ),
        ]
    }

    @MainActor private static var liveScene: CanvasScene {
        let document = CanvasDocument(canvas: CanvasModel(figures: shapeFigures))
        let controller = ToolController(document: document)
        func input(_ x: CGFloat, _ y: CGFloat, _ time: TimeInterval) -> PointerInput {
            PointerInput(location: point(x, y), timestamp: time)
        }
        func drag(_ from: CGPoint, _ to: CGPoint, endingAt time: TimeInterval) {
            controller.pointerDown(input(from.x, from.y, time - 0.5))
            for step in 1...10 {
                let part = CGFloat(step) / 10
                let x = from.x + (to.x - from.x) * part
                let y = from.y + (to.y - from.y) * part
                controller.pointerMoved(input(x, y + 8 * sin(part * 9), time - 0.5 + Double(part) / 2))
            }
            controller.pointerUp(input(to.x, to.y, time))
        }
        controller.tool = .fadePen
        controller.setColor(.green)
        drag(point(20, 70), point(220, 70), endingAt: sampleTime - 1.75)
        controller.tool = .laser
        controller.setColor(.red)
        drag(point(90, 130), point(170, 110), endingAt: sampleTime)
        controller.tool = .select
        // Moves the first rectangle, without letting go.
        controller.pointerDown(input(10, 30, sampleTime))
        controller.pointerMoved(input(30, 35, sampleTime))
        var scene = CanvasScene(controller: controller)
        scene.documentID = UUID()
        scene.live.eraser = .init(center: point(215, 120), radius: 8)
        scene.live.laserDot = .init(center: point(170, 110), style: .init(color: .red, width: 4))
        return scene
    }
}

extension Figure {
    fileprivate func rotated(by angle: CGFloat, to origin: CGPoint) -> Figure {
        var copy = self
        copy.transform = CGAffineTransform(translationX: origin.x, y: origin.y).rotated(by: angle)
        return copy
    }

    fileprivate func scaled(_ scale: CGFloat, to origin: CGPoint) -> Figure {
        var copy = self
        copy.transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        return copy
    }
}
