import CoreMedia
import CoreVideo
import Testing

@testable import CameraKit

private let red = Pixel(red: 220, green: 30, blue: 30)
private let green = Pixel(red: 30, green: 200, blue: 60)
private let blue = Pixel(red: 30, green: 60, blue: 220)
private let white = Pixel(red: 250, green: 250, blue: 250)
private let button = Pixel(red: 0, green: 0, blue: 0)

struct PhoneFramingTests {
    /// The screen of an upright phone: a camera picture in four colors, with buttons above and below.
    private let screen = picture(width: 390, height: 844) { x, y in
        if !(60..<784).contains(y) { return button }
        return y < 422 ? (x < 195 ? red : green) : (x < 195 ? blue : white)
    }

    private func corners(_ turns: Int, _ resolution: CameraResolution = .hd720) throws -> [Pixel] {
        let framing = PhoneFraming(quarterTurns: turns, resolution: resolution)
        let result = try #require(PhoneFramer().render(screen, as: framing))
        let (width, height) = (CVPixelBufferGetWidth(result), CVPixelBufferGetHeight(result))
        #expect(width == framing.size.width && height == framing.size.height)
        return [(2, 2), (width - 3, 2), (2, height - 3), (width - 3, height - 3)].map { pixel(result, $0.0, $0.1) }
    }

    /// Also shows that the buttons are cut off.
    @Test(arguments: [
        (0, [red, green, blue, white]), (4, [red, green, blue, white]), (2, [white, blue, green, red]),
    ]) func anUprightPhoneGivesAWidePicture(turns: Int, expected: [Pixel]) throws {
        for (result, color) in zip(try corners(turns), expected) { #expect(result.isClose(to: color, tolerance: 6)) }
    }

    /// The long side of the screen becomes the width. Its buttons at the ends are beyond the 16:9 in the middle.
    @Test(arguments: [(1, [blue, red, white, green]), (-1, [green, white, red, blue])])
    func aPhoneOnItsSideIsTurned(turns: Int, expected: [Pixel]) throws {
        for resolution in [CameraResolution.hd720, .hd1080] {
            for (result, color) in zip(try corners(turns, resolution), expected) {
                #expect(result.isClose(to: color, tolerance: 6))
            }
        }
    }

    /// Where the person was before the turn, the room would show.
    @Test func turningStartsWithANewMask() {
        let segmenter = FakeSegmenter(maskBuffer { _, _ in 255 })
        let processor = FrameProcessor(segmenter: segmenter)
        var settings = FrameProcessor.Settings(effect: .remove)
        settings.phoneFraming = PhoneFraming(quarterTurns: 0, resolution: .hd720)
        _ = processor.process(screen, settings: settings)
        #expect(processor.process(screen, settings: settings).reusedMask)
        _ = processor.process(screen, settings: settings)
        settings.phoneFraming?.quarterTurns = 1
        let turned = processor.process(screen, settings: settings)
        #expect(!turned.reusedMask && segmenter.calls == 3)
        #expect(turned.pixelBuffer.map(CVPixelBufferGetWidth) == 1280)
    }

    @Test func sixtyPicturesASecondBecomeThirty() {
        var limit = FrameRateLimit()
        let jitter = [0, 0.002, -0.002, 0.001]
        let accepted = (0..<120).filter {
            limit.accepts(CMTime(seconds: 5 + Double($0) / 60 + jitter[$0 % 4], preferredTimescale: 600_000))
        }
        #expect(accepted.count == 60)
        // The clock of a phone that was plugged in again starts anywhere.
        let restarted = limit.accepts(CMTime(seconds: 1, preferredTimescale: 600))
        #expect(restarted)
    }
}
