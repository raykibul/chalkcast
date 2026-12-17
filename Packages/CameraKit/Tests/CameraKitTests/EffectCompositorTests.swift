import CoreGraphics
import CoreVideo
import Testing

@testable import CameraKit

private let person = Pixel(red: 200, green: 40, blue: 40)
private let room = Pixel(red: 40, green: 160, blue: 80)

/// A person in the middle third, cut off by the bottom of the frame.
private func isPerson(_ x: Int, _ y: Int) -> Bool { (107..<213).contains(x) && y >= 60 }

private func makeScene() -> CVPixelBuffer { picture { isPerson($0, $1) ? person : room } }
private func makeMask() -> CVPixelBuffer { maskBuffer { isPerson($0, $1) ? 255 : 0 } }

struct EffectCompositorTests {
    let compositor = EffectCompositor()

    private func render(
        _ effect: BackgroundEffect,
        scene: CVPixelBuffer = makeScene(),
        mask: CVPixelBuffer? = makeMask(),
        outline: PersonOutline? = nil,
        fineEdges: Bool = false,
        mirrored: Bool = false
    ) throws -> CVPixelBuffer {
        try #require(
            compositor.render(
                scene,
                mask: mask,
                effect: effect,
                outline: outline,
                fineEdges: fineEdges,
                mirrored: mirrored
            )
        )
    }

    @Test func noneKeepsThePicture() throws {
        let result = try render(.none, mask: nil)
        #expect(CVPixelBufferGetWidth(result) == 320 && CVPixelBufferGetHeight(result) == 180)
        #expect(pixel(result, 5, 5).isClose(to: room, tolerance: 1))
        #expect(pixel(result, 160, 120).isClose(to: person, tolerance: 1))
    }

    @Test func removeLeavesOnlyThePerson() throws {
        let result = try render(.remove)
        for (x, y) in [(0, 0), (319, 0), (0, 179), (319, 179), (160, 20), (50, 100)] {
            #expect(pixel(result, x, y) == .clear)
        }
        for (x, y) in [(160, 120), (160, 179), (120, 100)] { #expect(pixel(result, x, y).isClose(to: person)) }
    }

    /// Premultiplied colors can never exceed alpha, and dividing by alpha must give back the original color. Wrong
    /// premultiplication shows up as a dark or bright rim.
    @Test func removeHasCorrectPremultipliedAlphaAtTheEdge() throws {
        let white = Pixel(red: 255, green: 255, blue: 255)
        // The sizes of the real thing: a 720p frame and Vision's balanced mask.
        let scene = picture(width: 1280, height: 720) { _, _ in white }
        let mask = maskBuffer(width: 512, height: 384) { x, _ in (170..<340).contains(x) ? 255 : 0 }
        let result = try render(.remove, scene: scene, mask: mask)
        var edgePixels = 0
        for x in 400..<880 {
            let value = pixel(result, x, 360)
            #expect(max(value.red, value.green, value.blue) <= value.alpha)
            #expect(
                value.isClose(to: Pixel(red: value.alpha, green: value.alpha, blue: value.alpha, alpha: value.alpha))
            )
            if (20...235).contains(value.alpha) { edgePixels += 1 }
        }
        #expect(edgePixels >= 4, "the edge should be soft")
    }

    /// Where the mask is unsure, at hair, strands stay and the gaps between them go.
    @Test(arguments: [false, true]) func fineEdgesKeepStrandsOfHair(mirrored: Bool) throws {
        let hair = Pixel(red: 40, green: 30, blue: 30)
        let wall = Pixel(red: 200, green: 200, blue: 190)
        // Dark stripes, 12 pixels high, reach out of a solid body between 400 and 800.
        let scene = picture(width: 1920, height: 1080) { x, y in
            (400..<800).contains(x) || ((340..<400).contains(x) && y % 24 < 12) ? hair : wall
        }
        let mask = maskBuffer(width: 480, height: 270) { x, _ in
            (100..<200).contains(x) ? 255 : (85..<100).contains(x) ? 150 : 0
        }
        func alpha(_ result: CVPixelBuffer, _ x: Int, _ y: Int) -> Int {
            Int(pixel(result, mirrored ? 1919 - x : x, y).alpha)
        }
        let soft = try render(.remove, scene: scene, mask: mask, mirrored: mirrored)
        let fine = try render(.remove, scene: scene, mask: mask, fineEdges: true, mirrored: mirrored)
        let (strand, gap) = (198, 210)
        #expect(abs(alpha(soft, 390, strand) - alpha(soft, 390, gap)) < 3)
        for x in [350, 390] { #expect(alpha(fine, x, strand) > alpha(fine, x, gap) + 20, "at \(x)") }
        for y in [0, strand, gap, 1079] {
            #expect(alpha(fine, 600, y) == 255, "the person is solid up to the border")
            #expect(alpha(fine, 200, y) == 0 && alpha(fine, 1000, y) == 0)
        }
        let nobody = try render(.remove, scene: scene, mask: maskBuffer { _, _ in 0 }, fineEdges: true)
        for x in stride(from: 0, to: 1920, by: 60) { #expect(pixel(nobody, x, strand) == .clear) }
    }

    @Test func aLineFollowsThePersonAndEndsWithTheFrame() throws {
        // As the camera delivers it: the line is 5 to 6 pixels wide.
        func isPerson(_ x: Int, _ y: Int) -> Bool { (400..<800).contains(x) && y >= 200 }
        let scene = picture(width: 1280, height: 720) { isPerson($0, $1) ? person : room }
        let mask = maskBuffer(width: 1280, height: 720) { isPerson($0, $1) ? 255 : 0 }
        let blue = Pixel(red: 0, green: 0, blue: 255)
        let line = PersonOutline(style: .line, red: 0, green: 0, blue: 1)
        let result = try render(.remove, scene: scene, mask: mask, outline: line)
        for (x, y) in [(397, 500), (802, 500), (600, 197), (397, 719)] {
            #expect(pixel(result, x, y).isClose(to: blue, tolerance: 12), "line at \(x), \(y)")
        }
        for (x, y) in [(600, 450), (410, 500), (600, 719)] { #expect(pixel(result, x, y).isClose(to: person)) }
        for (x, y) in [(380, 500), (820, 500), (600, 180), (5, 5)] { #expect(pixel(result, x, y) == .clear) }
        // The green room shows in no more than the one soft pixel that the cut-out always has.
        for x in 380..<399 {
            let value = pixel(result, x, 500)
            #expect(value.green < 50 && max(value.red, value.green, value.blue) <= value.alpha + 1, "\(x): \(value)")
        }
    }

    @Test func aGlowFadesOutward() throws {
        func isPerson(_ x: Int, _ y: Int) -> Bool { (400..<800).contains(x) && y >= 200 }
        let scene = picture(width: 1280, height: 720) { isPerson($0, $1) ? person : room }
        let mask = maskBuffer(width: 1280, height: 720) { isPerson($0, $1) ? 255 : 0 }
        let glow = PersonOutline(style: .glow, red: 1, green: 1, blue: 1)
        let result = try render(.remove, scene: scene, mask: mask, outline: glow)
        let alphas = [396, 385, 375, 365].map { pixel(result, $0, 500).alpha }
        #expect(alphas == alphas.sorted(by: >) && Set(alphas).count == 4)
        #expect(alphas[0] > 150 && alphas[3] < 60)
        #expect(pixel(result, 300, 500) == .clear)
        #expect(pixel(result, 600, 450).isClose(to: person))
    }

    @Test func anOutlineNeedsAPersonAndARemovedBackground() throws {
        let line = PersonOutline(style: .line, red: 1, green: 1, blue: 1)
        for mask in [nil, maskBuffer { _, _ in 0 }] {
            let result = try render(.remove, mask: mask, outline: line)
            for (x, y) in [(5, 5), (160, 120), (319, 179)] { #expect(pixel(result, x, y) == .clear) }
        }
        let replaced = BackgroundEffect.replace(.color(red: 0, green: 0, blue: 1))
        for x in stride(from: 0, to: 320, by: 3) {
            #expect(pixel(try render(replaced, outline: line), x, 120) == pixel(try render(replaced), x, 120))
        }
    }

    @Test func aRecycledBufferKeepsNothingOfTheFrameBefore() throws {
        for _ in 0..<5 { _ = try render(.none) }
        for _ in 0..<5 { #expect(pixel(try render(.remove), 10, 10) == .clear) }
    }

    @Test func withoutAMaskTheRoomStaysHidden() throws {
        let removed = try render(.remove, mask: nil)
        let replaced = try render(.replace(.color(red: 0, green: 0, blue: 1)), mask: nil)
        for (x, y) in [(5, 5), (160, 120), (300, 170)] {
            #expect(pixel(removed, x, y) == .clear)
            #expect(pixel(replaced, x, y).isClose(to: Pixel(red: 0, green: 0, blue: 255)))
        }
    }

    @Test func replaceWithColor() throws {
        let result = try render(.replace(.color(red: 0.2, green: 0.4, blue: 0.6)))
        #expect(pixel(result, 5, 5).isClose(to: Pixel(red: 51, green: 102, blue: 153)))
        #expect(pixel(result, 160, 120).isClose(to: person))
    }

    @Test func replaceWithImageFillsTheFrameAndIsNotMirrored() throws {
        // Twice as wide as the frame needs: gray margins that must be cropped, then red left and blue right.
        let wide = picture(width: 640, height: 180) { x, _ in
            if x < 150 || x >= 490 { return Pixel(red: 128, green: 128, blue: 128) }
            return x < 320 ? Pixel(red: 255, green: 0, blue: 0) : Pixel(red: 0, green: 0, blue: 255)
        }
        let image = BackgroundImage(try #require(cgImage(wide)))
        for mirrored in [false, true] {
            let result = try render(.replace(.image(image)), mirrored: mirrored)
            #expect(pixel(result, 2, 30).isClose(to: Pixel(red: 255, green: 0, blue: 0)))
            #expect(pixel(result, 317, 30).isClose(to: Pixel(red: 0, green: 0, blue: 255)))
            #expect(pixel(result, 160, 120).isClose(to: person))
        }
    }

    @Test func mirroringFlipsPictureAndMaskTogether() throws {
        let scene = picture { x, _ in x < 80 ? person : room }
        let mask = maskBuffer { x, _ in x < 80 ? 255 : 0 }
        let result = try render(.remove, scene: scene, mask: mask, mirrored: true)
        #expect(pixel(result, 310, 90).isClose(to: person))
        #expect(pixel(result, 10, 90) == .clear)
        #expect(pixel(try render(.none, scene: scene, mask: nil, mirrored: true), 310, 90).isClose(to: person))
    }

    /// The person is black here, so any bleeding into the blurred room shows as a dark halo.
    @Test(arguments: [0.3, 1.0]) func blurHasNoHaloAndNoDarkBorder(strength: Double) throws {
        let gray = Pixel(red: 180, green: 180, blue: 180)
        let scene = picture { isPerson($0, $1) ? Pixel(red: 0, green: 0, blue: 0) : gray }
        let result = try render(.blur(strength: strength), scene: scene)
        for x in Array(0..<100) + Array(220..<320) { #expect(pixel(result, x, 120).isClose(to: gray)) }
        for y in 0..<54 { #expect(pixel(result, 160, y).isClose(to: gray)) }
        #expect(pixel(result, 160, 120).isClose(to: Pixel(red: 0, green: 0, blue: 0)))
    }

    @Test func blurStrengthChangesHowMuchDetailIsLeft() throws {
        let scene = picture { x, _ in
            (x / 8).isMultiple(of: 2) ? Pixel(red: 255, green: 255, blue: 255) : Pixel(red: 0, green: 0, blue: 0)
        }
        let contrasts = try [0, 0.2, 0.5, 1].map { strength in
            let result = try render(.blur(strength: strength), scene: scene)
            let values = (40..<75).map { pixel(result, $0, 30).red }
            return values.max()! - values.min()!
        }
        #expect(contrasts[0] == 255)
        #expect(contrasts[0] > contrasts[1] && contrasts[1] > contrasts[2] && contrasts[2] >= contrasts[3])
        #expect(contrasts[3] < 10)
    }

    @Test func builtInBackgroundsAreOpaqueAndDifferent() throws {
        var pictures: [[UInt8]] = []
        for background in BuiltInBackground.allCases {
            let result = try render(.replace(.builtIn(background)), mask: nil)
            var sample: [UInt8] = []
            for x in stride(from: 0, to: 320, by: 20) {
                let value = pixel(result, x, 70)
                #expect(value.alpha == 255)
                sample += [UInt8(value.red), UInt8(value.green), UInt8(value.blue)]
            }
            pictures.append(sample)
        }
        #expect(Set(pictures).count == BuiltInBackground.allCases.count)
        #expect(BuiltInBackground.chalkboard.makeImage(width: 0, height: 10) == nil)
    }

    @Test func aConsumerThatKeepsEverythingCausesDropsNotGrowth() throws {
        var kept: [CVPixelBuffer] = []
        let scene = makeScene()
        for _ in 0..<PixelBufferPool.maximumBuffers {
            kept.append(try #require(compositor.render(scene, mask: nil, effect: .none, mirrored: false)))
        }
        #expect(compositor.render(scene, mask: nil, effect: .none, mirrored: false) == nil)
        kept.removeAll()
        #expect(compositor.render(scene, mask: nil, effect: .none, mirrored: false) != nil)
    }
}

func cgImage(_ buffer: CVPixelBuffer) -> CGImage? {
    var image: CGImage?
    PixelBuffers.draw(into: buffer) { context, _ in image = context.makeImage() }
    return image
}
