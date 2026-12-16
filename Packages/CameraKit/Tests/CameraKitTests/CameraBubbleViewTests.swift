import AppKit
import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import Testing

@testable import CameraKit

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct BubbleRendererTests {
    private let red = Pixel(red: 220, green: 30, blue: 30)

    /// Draws a frame as the bubble would and returns a function that reads the result.
    private func draw(
        _ frame: CVPixelBuffer?,
        _ shape: BubbleShape,
        width: Int,
        height: Int
    ) throws -> (Int, Int) -> Pixel {
        let renderer = try #require(BubbleRenderer())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        renderer.draw(frame, layout: .init(size: CGSize(width: width, height: height), shape: shape), into: target)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(
            &bytes,
            bytesPerRow: width * 4,
            from: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0
        )
        return { x, y in
            let start = (y * width + x) * 4
            return Pixel(
                red: Int(bytes[start + 2]),
                green: Int(bytes[start + 1]),
                blue: Int(bytes[start]),
                alpha: Int(bytes[start + 3])
            )
        }
    }

    @Test func aCircleIsRoundAndTransparentOutside() throws {
        let read = try draw(picture { _, _ in red }, .circle, width: 200, height: 200)
        for (x, y) in [(0, 0), (199, 0), (0, 199), (199, 199), (28, 28)] { #expect(read(x, y) == .clear) }
        for (x, y) in [(100, 100), (1, 100), (198, 100), (100, 1), (100, 198), (31, 31)] {
            #expect(read(x, y).isClose(to: red))
        }
        // The outline is smooth and premultiplied.
        let edge = (0..<200).map { read($0, 60) }.filter { (10...245).contains($0.alpha) }
        #expect(!edge.isEmpty)
        for value in edge { #expect(abs(value.red * 255 - red.red * value.alpha) <= 3 * 255) }
    }

    @Test func aCircleInAWideViewStaysACircle() throws {
        let read = try draw(picture { _, _ in red }, .circle, width: 300, height: 100)
        #expect(read(95, 50) == .clear && read(205, 50) == .clear)
        #expect(read(105, 50).isClose(to: red) && read(195, 50).isClose(to: red))
    }

    @Test func aRoundedRectangleOnlyLosesItsCorners() throws {
        let read = try draw(picture { _, _ in red }, .roundedRect, width: 320, height: 180)
        for (x, y) in [(0, 0), (319, 0), (0, 179), (319, 179)] { #expect(read(x, y) == .clear) }
        for (x, y) in [(0, 90), (319, 90), (160, 0), (160, 179), (10, 10)] { #expect(read(x, y).isClose(to: red)) }
    }

    @Test func aspectFillCropsTheSidesAndKeepsTheOrientation() throws {
        // 320 x 180 in a square: columns 70 to 250 stay.
        let frame = picture { x, y in
            if x < 66 || x >= 254 { return Pixel(red: 0, green: 255, blue: 0) }
            return y < 90 ? red : Pixel(red: 0, green: 0, blue: 255)
        }
        let read = try draw(frame, .roundedRect, width: 180, height: 180)
        for x in [0, 90, 179] {
            #expect(read(x, 60).isClose(to: red))
            #expect(read(x, 120).isClose(to: Pixel(red: 0, green: 0, blue: 255)))
        }
        let split = try draw(
            picture { x, _ in x < 160 ? red : Pixel(red: 0, green: 0, blue: 255) },
            .roundedRect,
            width: 180,
            height: 180
        )
        #expect(split(80, 90).isClose(to: red) && split(100, 90).isClose(to: Pixel(red: 0, green: 0, blue: 255)))
    }

    @Test func withTheBackgroundRemovedOnlyThePersonIsDrawn() throws {
        let cutOut = picture { x, _ in (140..<180).contains(x) ? red : .clear }
        let read = try draw(cutOut, .circle, width: 180, height: 180)
        for x in Array(0..<65) + Array(115..<180) { #expect(read(x, 90) == .clear) }
        #expect(read(90, 90).isClose(to: red))
    }

    @Test func fineDetailIsAveragedWhenTheBubbleIsSmall() throws {
        let lines = picture(width: 1280, height: 720) { _, y in
            y.isMultiple(of: 2) ? Pixel(red: 255, green: 255, blue: 255) : Pixel(red: 0, green: 0, blue: 0)
        }
        let read = try draw(lines, .circle, width: 120, height: 120)
        for y in 30..<90 { #expect(abs(read(60, y).red - 128) < 12) }
    }

    @Test func noFrameIsTransparent() throws {
        #expect(try draw(nil, .circle, width: 50, height: 50)(25, 25) == .clear)
    }

    @Test func drawsIntoItsLayerWithoutTheMainThread() async throws {
        let renderer = try #require(BubbleRenderer())
        let frame = CameraFrame(pixelBuffer: picture { _, _ in red }, time: .zero)
        renderer.show(frame.pixelBuffer)
        renderer.setLayout(.init(size: CGSize(width: 100, height: 100), shape: .circle))
        #expect(renderer.drawnFrames == 0, "nothing is drawn before the bubble is in a window")
        renderer.setVisible(true)
        #expect(await eventually { renderer.drawnFrames == 1 })
        #expect(renderer.layer.drawableSize == CGSize(width: 100, height: 100))
        renderer.setVisible(false)
    }
}

@MainActor
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct CameraBubbleViewTests {
    @Test func hostsATransparentMetalLayerAtFullResolution() async throws {
        let view = CameraBubbleView(frame: NSRect(x: 0, y: 0, width: 140, height: 140))
        let layer = try #require(view.layer as? CAMetalLayer)
        #expect(!layer.isOpaque && !view.isOpaque && layer.backgroundColor == nil)
        #expect(layer.shadowOpacity == 0 && layer.borderWidth == 0)
        view.setFrameSize(NSSize(width: 220, height: 220))
        view.renderer?.setVisible(true)
        // Without a window the view assumes a Retina display.
        #expect(await eventually { layer.drawableSize == CGSize(width: 440, height: 440) })
        view.renderer?.setVisible(false)
    }

    @Test func onlyVisiblePartsBelongToTheMouse() throws {
        let view = CameraBubbleView(frame: NSRect(x: 0, y: 0, width: 180, height: 180))
        #expect(!view.isVisible(at: CGPoint(x: 90, y: 90)), "empty")

        let red = Pixel(red: 220, green: 30, blue: 30)
        view.display(CameraFrame(pixelBuffer: picture { _, _ in red }, time: .zero))
        for (x, y) in [(90, 90), (2, 90), (90, 177), (30, 30)] { #expect(view.isVisible(at: CGPoint(x: x, y: y))) }
        for (x, y) in [(3, 3), (177, 3), (20, 20), (-5, 90), (90, 200)] {
            #expect(!view.isVisible(at: CGPoint(x: x, y: y)), "outside the circle at \(x), \(y)")
        }
        view.shape = .roundedRect
        #expect(view.isVisible(at: CGPoint(x: 20, y: 20)) && !view.isVisible(at: CGPoint(x: 1, y: 1)))

        // A person in the lower half and a transparent room. The picture's middle 180 columns are shown.
        let cutOut = picture { x, y in y >= 90 && (140..<180).contains(x) ? red : .clear }
        view.display(CameraFrame(pixelBuffer: cutOut, time: .zero))
        #expect(view.isVisible(at: CGPoint(x: 90, y: 45)))
        #expect(!view.isVisible(at: CGPoint(x: 90, y: 135)) && !view.isVisible(at: CGPoint(x: 150, y: 45)))
        view.clear()
        #expect(!view.isVisible(at: CGPoint(x: 90, y: 45)))
    }

    @Test func followsAPipelineUntilDisconnected() async throws {
        let view = CameraBubbleView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        view.renderer?.setVisible(true)
        let pipeline = CameraPipeline(source: SyntheticFrameSource(width: 64, height: 36))
        view.connect(to: pipeline)
        try await pipeline.start()
        #expect(await eventually { (view.renderer?.drawnFrames ?? 0) >= 4 })
        view.disconnect()
        try await Task.sleep(for: .milliseconds(100))
        let count = pipeline.statistics.deliveredFrames
        try await Task.sleep(for: .milliseconds(150))
        #expect(pipeline.statistics.deliveredFrames == count, "without consumers the pipeline rests")
        await pipeline.stop()
        view.renderer?.setVisible(false)
    }
}
