import AnnotationKit
import CoreGraphics
import Foundation
import Metal
import Testing

@testable import AnnotationRender

/// Prints timings; checks nothing, because numbers depend on the machine. Run with:
/// `BENCHMARK=1 swift test -c release --package-path Packages/AnnotationRender --filter Benchmarks`
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BENCHMARK"] == "1"))
struct Benchmarks {
    private let viewport = CanvasViewport(size: CGSize(width: 1728, height: 1117), scale: 2)

    /// Mostly handwriting (80 points each), some shapes and text.
    private var lesson: [Figure] {
        (0..<500).map { index in
            let origin = point(CGFloat(index % 25) * 66 + 20, CGFloat(index / 25) * 54 + 20)
            switch index % 10 {
            case 0: return makeFigure(.rect, [origin, point(origin.x + 50, origin.y + 40)])
            case 1: return makeFigure(.arrow, [origin, point(origin.x + 50, origin.y + 40)])
            case 2: return makeFigure(.text, [origin], width: 2, text: "Text")
            case 3:
                return makeFigure(.highlighter, [origin, point(origin.x + 60, origin.y)], width: 20, opacity: 0.4)
            default: return scribble(points: 80, at: origin)
            }
        }
    }

    private func scribble(points count: Int, at origin: CGPoint) -> Figure {
        makeFigure(
            .stroke,
            (0..<count).map { step in
                let t = CGFloat(step)
                return point(origin.x + t * 0.6 + 8 * cos(t * 0.5), origin.y + 20 + 15 * sin(t * 0.5))
            }
        )
    }

    /// `body` returns the GPU time in seconds, if there is any.
    private func measure(_ name: String, runs: Int = 30, _ body: () -> TimeInterval?) {
        var totals: [Double] = []
        var gpuTimes: [Double] = []
        for _ in 0..<runs {
            var gpuTime: TimeInterval?
            totals.append(ContinuousClock().measure { gpuTime = body() } / .milliseconds(1))
            if let gpuTime { gpuTimes.append(gpuTime * 1000) }
        }
        func text(_ value: Double) -> String { String(format: "%.2f ms", value) }
        let gpu = gpuTimes.isEmpty ? "" : ", of which GPU \(text(gpuTimes.sorted()[gpuTimes.count / 2]))"
        print("BENCH \(name): \(text(totals.sorted()[runs / 2]))\(gpu), slowest \(text(totals.max() ?? 0))")
    }

    @Test func metal() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        print("BENCH device \(device.name), \(viewport.pixelWidth)x\(viewport.pixelHeight)")
        let renderer = try MetalCanvasRenderer(device: device)
        var scene = CanvasScene(figures: lesson)
        func draw() -> TimeInterval? { renderer.drawOffscreen(scene, viewport: viewport, at: 0)?.gpuTime }

        measure("committed redraw, 500 figures, first time (builds meshes)", runs: 15) {
            // New identities, so that no mesh can be reused.
            scene.figures = lesson
            scene.revision += 1
            return draw()
        }
        measure("committed redraw, 500 figures") {
            scene.revision += 1
            return draw()
        }
        measure("live frame, nothing live") { draw() }
        for count in [100, 1000, 5000] {
            measure("live frame, stroke of \(count) points") {
                var stroke = scribble(points: count, at: point(50, 300))
                stroke.style.width = 5
                scene.live.figures = [stroke]
                return draw()
            }
        }
        scene.live = LiveContent()
        scene.live.figures = scene.figures
        measure("live frame, moving all 500 figures") {
            scene.live.figures = scene.live.figures.map { $0.moved(by: CGVector(dx: 1, dy: 0)) }
            return draw()
        }
    }

    @Test func coreGraphics() {
        let renderer = CoreGraphicsCanvasRenderer()
        var scene = CanvasScene(figures: lesson)
        measure("Core Graphics committed redraw, 500 figures", runs: 5) {
            scene.revision += 1
            _ = renderer.image(of: scene, viewport: viewport, at: 0)
            return nil
        }
        scene.live.figures = [scribble(points: 100, at: point(50, 300))]
        measure("Core Graphics live frame") {
            _ = renderer.image(of: scene, viewport: viewport, at: 0)
            return nil
        }
    }
}
