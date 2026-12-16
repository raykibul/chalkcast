import AnnotationKit
import CoreGraphics
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import AnnotationRender

private final class RecordingRenderer: CanvasRenderer {
    var committedRedrawCount = 0
    var times: [TimeInterval] = []
    var isReady = true

    func makeLayer() -> CALayer { CALayer() }
    func present(_ scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval, on layer: CALayer) -> Bool {
        if isReady { times.append(time) }
        return isReady
    }
    func image(of scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval) -> CGImage? { nil }
}

@Suite struct RenderLoopTests {
    private let renderer = RecordingRenderer()
    private let viewport = CanvasViewport(size: CGSize(width: 10, height: 10), scale: 1)

    @Test func drawsOnceAndStops() {
        let loop = RenderLoop(renderer: renderer, layer: CALayer()) {}
        #expect(!loop.step(at: 0))
        loop.submit(.init(scene: CanvasScene(figures: []), viewport: viewport))
        #expect(loop.step(at: 1))
        #expect(!loop.step(at: 2))
        #expect(!loop.step(at: 3))
        #expect(renderer.times == [1])
    }

    @MainActor @Test func drawsWhileTheLaserFadesAndOnceMore() {
        let controller = ToolController(document: CanvasDocument())
        controller.tool = .laser
        controller.laserLifetime = 1
        controller.pointerDown(PointerInput(location: .zero, timestamp: 10))
        controller.pointerUp(PointerInput(location: point(9, 9), timestamp: 10))
        let endings = Atomic(0)
        let loop = RenderLoop(renderer: renderer, layer: CALayer()) { endings.add(1, ordering: .relaxed) }
        loop.submit(.init(scene: CanvasScene(controller: controller), viewport: viewport))
        #expect(loop.step(at: 10))
        #expect(loop.step(at: 10.5))
        #expect(endings.load(ordering: .relaxed) == 0)
        #expect(loop.step(at: 11.1))
        #expect(endings.load(ordering: .relaxed) == 1)
        #expect(!loop.step(at: 11.2))
        #expect(renderer.times == [10, 10.5, 11.1])
    }

    @Test func emptyViewsDoNotKeepTheDisplayLinkRunning() {
        let loop = RenderLoop(renderer: renderer, layer: CALayer()) {}
        renderer.isReady = false
        loop.submit(.init(scene: CanvasScene(figures: []), viewport: CanvasViewport(size: .zero, scale: 2)))
        #expect(!loop.step(at: 1))
        renderer.isReady = true
        loop.submit(.init(scene: CanvasScene(figures: []), viewport: viewport))
        #expect(loop.step(at: 2))
        #expect(renderer.times == [2])
    }

    @Test func triesAgainWhenTheLayerIsNotReady() {
        let loop = RenderLoop(renderer: renderer, layer: CALayer()) {}
        loop.submit(.init(scene: CanvasScene(figures: []), viewport: viewport))
        renderer.isReady = false
        #expect(loop.step(at: 1))
        renderer.isReady = true
        #expect(loop.step(at: 2))
        #expect(renderer.times == [2])
    }
}
