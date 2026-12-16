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

    @Test func anOlderMaskCountsLess() {
        let smoother = MaskSmoother()
        smoother.update(with: maskBuffer { _, _ in 255 })
        smoother.update(with: maskBuffer { x, _ in x < 160 ? 0 : 255 }, elapsedFrames: 2)
        // As after two updates in a row: 0.3 x 0.3.
        #expect(abs(maskValue(smoother.mask, 10, 10)! - 23) <= 2)
        #expect(maskValue(smoother.mask, 300, 10) == 255)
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

    func pause(_ duration: Duration) { time += duration }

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
        func run() -> Bool {
            processor.process(frame, settings: .init(effect: .remove, maskInterval: .everyFrame)).reusedMask
        }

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

    @Test(arguments: [
        (MaskInterval.everyFrame, [false, false, false, false, false, false]),
        (.everySecondFrame, [false, true, false, true, false, true]),
        (.everyThirdFrame, [false, true, true, false, true, true]),
    ])
    func theMaskIsComputedAtTheChosenInterval(interval: MaskInterval, reused: [Bool]) {
        // An empty room counts as an answer, too. Slow frames do not add another reuse at longer intervals.
        for (mask, duration) in [(maskBuffer { _, _ in 255 }, 10), (nil, 10), (nil, interval == .everyFrame ? 10 : 50)]
        {
            let clock = FakeClock()
            clock.frameDuration = .milliseconds(duration)
            let segmenter = FakeSegmenter(mask)
            let processor = FrameProcessor(segmenter: segmenter, now: clock.now)
            let frame = picture { _, _ in room }
            let settings = FrameProcessor.Settings(effect: .remove, maskInterval: interval)
            #expect(reused.map { _ in processor.process(frame, settings: settings).reusedMask } == reused)
            #expect(segmenter.calls == reused.filter { !$0 }.count)
        }
        #expect(FrameProcessor.Settings().maskInterval == .everySecondFrame)
    }

    /// The person stood on the left and walks away while segmentation fails.
    @Test(arguments: MaskInterval.allCases)
    func whenSegmentationKeepsFailingEverythingIsHidden(interval: MaskInterval) throws {
        // Fine stripes, so a blurred picture is told apart from the raw one.
        let white = Pixel(red: 255, green: 255, blue: 255)
        let black = Pixel(red: 0, green: 0, blue: 0)
        let frame = picture { x, _ in (x / 4).isMultiple(of: 2) ? white : black }
        let blue = BackgroundEffect.replace(.color(red: 0, green: 0, blue: 1))
        for effect in [BackgroundEffect.remove, .blur(strength: 1), blue] {
            let segmenter = FakeSegmenter(maskBuffer { x, _ in x < 160 ? 255 : 0 })
            let processor = FrameProcessor(segmenter: segmenter, now: FakeClock().now)
            let settings = FrameProcessor.Settings(effect: effect, maskInterval: interval)
            func next() throws -> Pixel {
                pixel(try #require(processor.process(frame, settings: settings).pixelBuffer), 65, 90)
            }
            #expect(try next().isClose(to: white))
            segmenter.result = .failure(FakeSegmenter.Failure())
            for _ in 0..<FrameProcessor.maximumMaskAge { #expect(try next().isClose(to: white)) }
            for _ in 0..<5 {
                let value = try next()
                switch effect {
                case .remove: #expect(value == .clear)
                case .replace: #expect(value.isClose(to: Pixel(red: 0, green: 0, blue: 255)))
                default: #expect((100...220).contains(value.red) && value.alpha == 255)
                }
            }
            // And back to normal as soon as it works again.
            segmenter.result = .success(maskBuffer { x, _ in x < 160 ? 255 : 0 })
            #expect(try next().isClose(to: white))
        }
    }

    @Test func aMaskFromBeforeAPauseIsNotUsed() throws {
        let segmenter = FakeSegmenter(maskBuffer { x, _ in x < 160 ? 255 : 0 })
        let clock = FakeClock()
        let processor = FrameProcessor(segmenter: segmenter, now: clock.now)
        let frame = picture { _, _ in room }
        _ = processor.process(frame, settings: .init(effect: .remove))
        clock.pause(.seconds(5))
        segmenter.result = .failure(FakeSegmenter.Failure())
        let result = try #require(processor.process(frame, settings: .init(effect: .remove)).pixelBuffer)
        #expect(pixel(result, 50, 90) == .clear)
    }
}
