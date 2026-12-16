import AnnotationKit
import CoreGraphics
import Metal
import Testing

@testable import AnnotationRender

@MainActor @Suite struct SnapshotTests {
    @Test(arguments: SampleScene.allCases)
    func coreGraphicsMatchesReference(sample: SampleScene) throws {
        let renderer = CoreGraphicsCanvasRenderer()
        let image = try #require(renderer.image(of: sample.scene, viewport: SampleScene.viewport, at: sampleTime))
        if References.isRecording {
            References.save(image, sample.rawValue)
            return
        }
        let reference = try #require(References.load(sample.rawValue), "no reference image")
        let difference = try #require(Difference(Pixels(image), Pixels(reference)), "sizes differ")
        // The slack is for other macOS versions, whose fonts and edge smoothing differ a little.
        #expect(difference.mean < 2 && difference.outliers < 0.02, "\(difference)")
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil), arguments: SampleScene.allCases, [1.0, 2.0])
    func metalAgreesWithCoreGraphics(sample: SampleScene, scale: Double) throws {
        let viewport = CanvasViewport(size: SampleScene.viewport.size, scale: scale)
        let scene = sample.scene
        let device = try #require(MTLCreateSystemDefaultDevice())
        let expected = try #require(CoreGraphicsCanvasRenderer().image(of: scene, viewport: viewport, at: sampleTime))
        let image = try #require(
            try MetalCanvasRenderer(device: device).image(of: scene, viewport: viewport, at: sampleTime)
        )
        let difference = try #require(Difference(Pixels(image), Pixels(expected)))
        // Four samples per pixel against exact coverage: edges may differ by a quarter step.
        #expect(difference.mean < 4 && difference.outliers < 0.01, "\(difference)")
    }
}

/// Runs the same checks on both renderers.
@MainActor @Suite struct RendererBehaviorTests {
    static let viewport = CanvasViewport(size: CGSize(width: 40, height: 40), scale: 1)
    static let renderers: [any CanvasRenderer] =
        [CoreGraphicsCanvasRenderer()]
        + (MTLCreateSystemDefaultDevice().flatMap { try? MetalCanvasRenderer(device: $0) }.map { [$0] } ?? [])

    private func pixel(_ scene: CanvasScene, at x: Int = 20, _ y: Int = 20, with renderer: any CanvasRenderer) throws
        -> [Int]
    {
        Pixels(try #require(renderer.image(of: scene, viewport: Self.viewport, at: 0)))[x, y]
    }

    private func isClose(_ first: [Int], _ second: [Int]) -> Bool {
        zip(first, second).allSatisfy { abs($0 - $1) <= 2 }
    }

    @Test func committedContentIsDrawnOnlyWhenItChanges() throws {
        for renderer in Self.renderers {
            let document = CanvasDocument()
            let controller = ToolController(document: document)
            controller.pointerDown(PointerInput(location: point(5, 5), timestamp: 0))
            let start = renderer.committedRedrawCount
            func draw(_ viewport: CanvasViewport = Self.viewport) throws {
                _ = try #require(renderer.image(of: CanvasScene(controller: controller), viewport: viewport, at: 0))
            }
            for step in 0..<10 {
                controller.pointerMoved(PointerInput(location: point(CGFloat(step) * 4, 20), timestamp: 0))
                try draw()
            }
            #expect(renderer.committedRedrawCount - start == 1)
            controller.pointerUp(PointerInput(location: point(40, 20), timestamp: 0))
            try draw()
            try draw()
            #expect(renderer.committedRedrawCount - start == 2)
            try draw(CanvasViewport(size: Self.viewport.size, scale: 2))
            #expect(renderer.committedRedrawCount - start == 3)
            controller.switchDocument(to: CanvasDocument())
            try draw(CanvasViewport(size: Self.viewport.size, scale: 2))
            #expect(renderer.committedRedrawCount - start == 4)
        }
    }

    @Test func scaleDecidesTheImageSize() throws {
        for renderer in Self.renderers {
            for scale in [1.0, 2.0, 1.5] {
                let viewport = CanvasViewport(size: CGSize(width: 33, height: 21), scale: scale)
                let image = try #require(renderer.image(of: CanvasScene(figures: []), viewport: viewport, at: 0))
                #expect(image.width == Int((33 * scale).rounded(.up)))
            }
            let empty = CanvasViewport(size: .zero, scale: 2)
            #expect(renderer.image(of: CanvasScene(figures: []), viewport: empty, at: 0) == nil)
        }
    }

    @Test func translucentStrokesDoNotDarkenWhereTheyCross() throws {
        let cross = makeFigure(
            .stroke,
            [point(5, 20), point(35, 20), point(35, 35), point(20, 35), point(20, 5)],
            color: .blue,
            width: 8,
            opacity: 0.5
        )
        for renderer in Self.renderers {
            let scene = CanvasScene(figures: [cross])
            #expect(isClose(try pixel(scene, at: 20, 20, with: renderer), try pixel(scene, at: 8, 20, with: renderer)))
        }
    }

    @Test func moreTranslucentFiguresThanStencilValues() throws {
        // Number 1 and number 256 get the same stencil value and both cover the center.
        let figures = (1...256).map { number in
            let y: CGFloat = number == 1 || number == 256 ? 20 : 5
            return makeFigure(.stroke, [point(5, y), point(35, y)], color: .blue, width: 8, opacity: 0.5)
        }
        for renderer in Self.renderers {
            let alpha = try pixel(CanvasScene(figures: figures), with: renderer)[3]
            #expect(abs(alpha - 191) <= 2, "\(alpha)")
        }
    }

    @Test func highlighterMultipliesOnTheBoard() throws {
        let black = makeFigure(.stroke, [point(0, 20), point(40, 20)], color: InkColor(hex: 0), width: 8)
        let ink = InkColor(red: 1, green: 0.8, blue: 0)
        let marker = makeFigure(.highlighter, [point(0, 20), point(40, 20)], color: ink, width: 30, opacity: 0.5)
        for renderer in Self.renderers {
            let scene = CanvasScene(figures: [black, marker], background: BoardBackground())
            // Black stays black; white becomes 1 - 0.5 * (1 - ink).
            #expect(isClose(try pixel(scene, with: renderer), [0, 0, 0, 255]))
            #expect(isClose(try pixel(scene, at: 20, 10, with: renderer), [128, 230, 255, 255]))
        }
    }

    @Test func highlighterOnOverlayLooksLikeMultiplyOverWhite() throws {
        let ink = InkColor(red: 1, green: 0.4, blue: 0.7)
        let marker = makeFigure(.highlighter, [point(0, 20), point(40, 20)], color: ink, width: 30, opacity: 0.5)
        for renderer in Self.renderers {
            let color = try pixel(CanvasScene(figures: [marker]), with: renderer)
            let overWhite = color.prefix(3).map { $0 + 255 - color[3] }
            #expect(isClose(overWhite, [217, 179, 255]))
            // Haze over black text: none in the weakest channel. Plain transparency would leave 51.
            #expect(color[1] <= 1)
        }
    }

    @Test func highlighterShowsOnDarkBoards() throws {
        let marker = makeFigure(.highlighter, [point(0, 20), point(40, 20)], color: .yellow, width: 30, opacity: 0.4)
        let background = BoardBackground(board: .black)
        for renderer in Self.renderers {
            let color = try pixel(CanvasScene(figures: [marker], background: background), with: renderer)
            #expect(color[2] > 100)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func meshesOfFadedStrokesAreFreed() throws {
        let renderer = try MetalCanvasRenderer(device: try #require(MTLCreateSystemDefaultDevice()))
        let controller = ToolController(document: CanvasDocument())
        controller.tool = .fadePen
        controller.fadePenLifetime = 1
        for stroke in 0..<200 {
            let time = Double(stroke) * 2
            controller.pointerDown(PointerInput(location: point(5, 5), timestamp: time))
            controller.pointerUp(PointerInput(location: point(30, 30), timestamp: time))
            _ = renderer.drawOffscreen(CanvasScene(controller: controller), viewport: Self.viewport, at: time)
        }
        #expect(renderer.committedRedrawCount == 1)
        #expect(renderer.cachedFigureCount <= 65)
    }

    @Test func hiddenFiguresAreNotDrawn() throws {
        let figure = makeFigure(.stroke, [point(0, 20), point(40, 20)], width: 10)
        for renderer in Self.renderers {
            let hidden = CanvasScene(figures: [figure], hiddenFigureIDs: [figure.id])
            #expect(try pixel(hidden, with: renderer)[3] == 0)
            #expect(try pixel(CanvasScene(figures: [figure]), with: renderer)[3] == 255)
        }
    }
}
