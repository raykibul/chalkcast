import CoreVideo
import Testing

@testable import CameraKit

struct MaskSmootherTests {
    @Test func blendsNewAndPreviousMask() {
        let smoother = MaskSmoother()
        smoother.update(with: maskBuffer { _, _ in 255 })
        #expect(maskValue(smoother.mask, 10, 10) == 255)
        // Left half: the person moved away.
        smoother.update(with: maskBuffer { x, _ in x < 160 ? 0 : 255 })
        #expect(abs(maskValue(smoother.mask, 10, 10)! - 77) <= 2)
        #expect(maskValue(smoother.mask, 300, 10) == 255)
        for _ in 0..<8 { smoother.update(with: maskBuffer { x, _ in x < 160 ? 0 : 255 }) }
        #expect(maskValue(smoother.mask, 10, 10) == 0)
    }

    @Test func faintNoiseCountsAsNobody() {
        let smoother = MaskSmoother()
        smoother.update(with: maskBuffer { x, y in UInt8((x * 7 + y * 13) % 100) })
        #expect(maskValue(smoother.mask, 13, 0) == 0 || smoother.mask == nil)
        smoother.update(with: maskBuffer { _, _ in 255 })
        for _ in 0..<8 { smoother.update(with: maskBuffer { x, y in UInt8((x * 7 + y * 13) % 100) }) }
        for x in 0..<320 { #expect(maskValue(smoother.mask, x, 50) == 0) }
    }

    @Test func aDifferentMaskSizeStartsOver() {
        let smoother = MaskSmoother()
        smoother.update(with: maskBuffer { _, _ in 255 })
        smoother.update(with: maskBuffer(width: 64, height: 48) { x, _ in x < 32 ? 0 : 255 })
        #expect(maskValue(smoother.mask, 5, 5) == 0)
        #expect(maskValue(smoother.mask, 60, 5) == 255)
    }
}

/// Moves on by a set amount every time a frame is measured.
private final class FakeClock {
    var frameDuration = Duration.milliseconds(10)
    private var time = ContinuousClock.now
    private var isEnd = false

    func now() -> ContinuousClock.Instant {
        if isEnd { time += frameDuration }
        isEnd.toggle()
        return time
    }
}

struct FrameProcessorTests {
    private let room = Pixel(red: 40, green: 160, blue: 80)

    @Test func aSlowFrameReusesTheMaskForExactlyOneFrame() {
        let segmenter = FakeSegmenter(maskBuffer { _, _ in 255 })
        let clock = FakeClock()
        let processor = FrameProcessor(segmenter: segmenter, now: clock.now)
        let frame = picture { _, _ in room }
        func run() -> Bool { processor.process(frame, settings: .init(effect: .remove)).reusedMask }

        #expect([run(), run()] == [false, false])
        clock.frameDuration = .milliseconds(34)
        #expect([run(), run(), run(), run()] == [false, true, false, true])
        #expect(segmenter.calls == 4)
        clock.frameDuration = .milliseconds(33)
        #expect([run(), run(), run()] == [false, false, false])
    }

    @Test func nobodyInFrameGivesATransparentBubble() throws {
        for mask in [nil, maskBuffer { _, _ in 0 }, maskBuffer { x, _ in UInt8(x % 90) }] {
            let processor = FrameProcessor(segmenter: FakeSegmenter(mask))
            let output = processor.process(picture { _, _ in room }, settings: .init(effect: .remove))
            let result = try #require(output.pixelBuffer)
            for x in stride(from: 0, to: 320, by: 5) { #expect(pixel(result, x, 90) == .clear) }
        }
    }

    @Test func failedSegmentationNeverShowsTheRoom() throws {
        let segmenter = FakeSegmenter(nil)
        segmenter.result = .failure(FakeSegmenter.Failure())
        let processor = FrameProcessor(segmenter: segmenter, now: FakeClock().now)
        let frame = picture { _, _ in room }
        let first = try #require(processor.process(frame, settings: .init(effect: .remove)).pixelBuffer)
        #expect(pixel(first, 100, 100) == .clear)
        // With an earlier mask the person stays visible.
        segmenter.result = .success(maskBuffer { x, _ in x < 160 ? 255 : 0 })
        _ = processor.process(frame, settings: .init(effect: .remove))
        segmenter.result = .failure(FakeSegmenter.Failure())
        let later = try #require(processor.process(frame, settings: .init(effect: .remove)).pixelBuffer)
        #expect(pixel(later, 50, 100).isClose(to: room))
        #expect(pixel(later, 300, 100) == .clear)
    }

    @Test func segmentationOnlyRunsWhenAnEffectNeedsIt() {
        let segmenter = FakeSegmenter(maskBuffer { _, _ in 255 })
        let processor = FrameProcessor(segmenter: segmenter, now: FakeClock().now)
        let frame = picture { _, _ in room }
        for effect in [BackgroundEffect.none, .blur(strength: 0)] {
            _ = processor.process(frame, settings: .init(effect: effect))
        }
        #expect(segmenter.calls == 0)
        _ = processor.process(frame, settings: .init(effect: .blur(strength: 0.5)))
        #expect(segmenter.calls == 1)
    }

    @Test func automaticQualityFollowsTheSystemAndAChoiceOverridesIt() {
        let segmenter = FakeSegmenter(maskBuffer { _, _ in 255 })
        var savesPower = true
        let processor = FrameProcessor(segmenter: segmenter, now: FakeClock().now, prefersFastQuality: { savesPower })
        let frame = picture { _, _ in room }
        func run(_ quality: SegmentationQuality) -> Bool {
            _ = processor.process(frame, settings: .init(effect: .remove, quality: quality))
            return segmenter.usesFastQuality
        }
        #expect(run(.automatic))
        #expect(!run(.balanced))
        #expect(run(.fast))
        savesPower = false
        #expect(!run(.automatic))
        // A change is noticed within about a second.
        savesPower = true
        let noticed = (0..<30).contains { _ in run(.automatic) }
        #expect(noticed)
    }
}
