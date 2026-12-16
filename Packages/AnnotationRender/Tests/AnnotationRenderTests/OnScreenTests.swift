import AnnotationKit
import AppKit
import Metal
import Synchronization
import Testing

@testable import AnnotationRender

/// Counts the frames that really reach the layer.
private final class CountingRenderer: CanvasRenderer {
    let wrapped: any CanvasRenderer
    let presented = Atomic(0)
    let onMainThread = Atomic(0)

    init(_ wrapped: any CanvasRenderer) { self.wrapped = wrapped }

    var committedRedrawCount: Int { wrapped.committedRedrawCount }
    func makeLayer() -> CALayer { wrapped.makeLayer() }
    func present(_ scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval, on layer: CALayer) -> Bool {
        guard wrapped.present(scene, viewport: viewport, at: time, on: layer) else { return false }
        presented.add(1, ordering: .relaxed)
        if Thread.isMainThread { onMainThread.add(1, ordering: .relaxed) }
        return true
    }
    func image(of scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval) -> CGImage? {
        wrapped.image(of: scene, viewport: viewport, at: time)
    }
}

/// Shows a small click-through window for about two seconds, so it only runs when asked for with ONSCREEN=1, on a
/// Mac whose display is awake.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ONSCREEN"] == "1"))
struct OnScreenTests {
    @Test(arguments: [true, false])
    func displayLinkRunsOnlyWhileSomethingAnimates(usesMetal: Bool) async throws {
        _ = NSApplication.shared
        let controller = ToolController(document: CanvasDocument())
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = CountingRenderer(
            usesMetal ? try MetalCanvasRenderer(device: device) : CoreGraphicsCanvasRenderer()
        )
        let view = CanvasLayerView(controller: controller, background: nil, renderer: renderer)
        let panel = NSPanel(
            contentRect: NSRect(x: 40, y: 40, width: 120, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.close() }

        func frames(during seconds: Double) async throws -> Int {
            let before = renderer.presented.load(ordering: .relaxed)
            try await Task.sleep(for: .seconds(seconds))
            return renderer.presented.load(ordering: .relaxed) - before
        }
        #expect(try await frames(during: 0.4) >= 1)
        #expect(try await frames(during: 0.3) == 0)

        controller.tool = .laser
        controller.laserLifetime = 0.5
        let now = CACurrentMediaTime()
        controller.pointerDown(PointerInput(location: point(10, 10), timestamp: now))
        controller.pointerMoved(PointerInput(location: point(90, 60), timestamp: now))
        controller.pointerUp(PointerInput(location: point(90, 60), timestamp: now))
        let fading = try await frames(during: 0.7)
        print("BENCH on screen, \(usesMetal ? "Metal" : "Core Graphics"): \(fading) frames in 0.5 s of fading")
        #expect(fading > 15)
        #expect(controller.liveContent.transients.isEmpty)
        #expect(try await frames(during: 0.3) == 0)
        #expect(renderer.onMainThread.load(ordering: .relaxed) == 0)
    }
}
