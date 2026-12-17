import CoreVideo
import Foundation

/// Everything that happens to one frame between the camera and the consumers. Used from the pipeline queue only.
final class FrameProcessor {
    struct Settings: Equatable, Sendable {
        var effect: BackgroundEffect = .none
        var outline: PersonOutline?
        var isMirrored = false
        var quality: SegmentationQuality = .automatic
        var maskInterval: MaskInterval = .everySecondFrame
        var hasFineEdges = false
        var phoneFraming: PhoneFraming?
    }

    struct Output {
        var pixelBuffer: CVPixelBuffer?
        var duration: Duration
        var reusedMask: Bool
    }

    /// One frame at 30 fps. A slower frame makes the next one reuse its mask (spec 7.2).
    static let frameBudget = Duration.milliseconds(33)
    /// When segmentation fails, the last mask is used for this many frames at most.
    static let maximumMaskAge = 3
    /// Older masks are never used, for example after a time without consumers.
    static let maximumMaskDuration = Duration.milliseconds(500)

    private let segmenter: any PersonSegmenting
    private let now: () -> ContinuousClock.Instant
    private let prefersFastQuality: () -> Bool
    private let smoother = MaskSmoother()
    private let compositor = EffectCompositor()
    private lazy var framer = PhoneFramer()
    private var lastFraming: PhoneFraming?
    /// When the last successful segmentation began; nil when there is no current mask. The mask itself can be empty.
    private var lastMaskTime: ContinuousClock.Instant?
    private var framesSinceMask = 0
    private var lastMaskWasSlow = false
    private var isFailing = false
    private var framesUntilQualityCheck = 0

    init(
        segmenter: any PersonSegmenting,
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        prefersFastQuality: @escaping () -> Bool = FrameProcessor.systemPrefersFastQuality
    ) {
        self.segmenter = segmenter
        self.now = now
        self.prefersFastQuality = prefersFastQuality
    }

    static func systemPrefersFastQuality() -> Bool {
        #if arch(x86_64)
            true
        #else
            ProcessInfo.processInfo.isLowPowerModeEnabled
        #endif
    }

    /// Forgets the previous mask; call when the picture jumps, such as after switching cameras.
    func reset() {
        forgetMask()
        framesUntilQualityCheck = 0
    }

    private func forgetMask() {
        smoother.reset()
        lastMaskTime = nil
        framesSinceMask = 0
        lastMaskWasSlow = false
    }

    func process(_ original: CVPixelBuffer, settings: Settings) -> Output {
        let start = now()
        var reusedMask = false
        // A mask from before the picture was turned is in the wrong place.
        if settings.phoneFraming != lastFraming { forgetMask() }
        lastFraming = settings.phoneFraming
        var picture = original
        if let framing = settings.phoneFraming {
            guard let framed = framer.render(original, as: framing) else {
                return Output(pixelBuffer: nil, duration: now() - start, reusedMask: false)
            }
            picture = framed
        }
        if settings.effect.needsMask {
            if let lastMaskTime, start - lastMaskTime > Self.maximumMaskDuration { forgetMask() }
            updateQuality(settings.quality)
            framesSinceMask += 1
            // At any interval above 1 the frame after a slow one reuses its mask anyway.
            let interval = max(settings.maskInterval.frames, lastMaskWasSlow ? 2 : 1)
            if lastMaskTime != nil, framesSinceMask < interval {
                reusedMask = true
            } else {
                updateMask(for: picture, at: start)
            }
        } else if lastMaskTime != nil {
            // A mask from before the effect was off would be in the wrong place when it is switched on again.
            forgetMask()
        }
        let result = compositor.render(
            picture,
            mask: smoother.mask,
            effect: settings.effect,
            outline: settings.outline,
            fineEdges: settings.hasFineEdges,
            mirrored: settings.isMirrored
        )
        let duration = now() - start
        if !reusedMask { lastMaskWasSlow = duration > Self.frameBudget }
        return Output(pixelBuffer: result, duration: duration, reusedMask: reusedMask)
    }

    private func updateMask(for picture: CVPixelBuffer, at time: ContinuousClock.Instant) {
        do {
            smoother.update(with: try segmenter.mask(for: picture), elapsedFrames: framesSinceMask)
            lastMaskTime = time
            framesSinceMask = 0
            isFailing = false
        } catch {
            if !isFailing {
                log.error("Segmentation failed: \(error.localizedDescription, privacy: .public)")
            }
            isFailing = true
            // The next frame tries again. Soon the person is no longer where the old mask says, and the room would show
            // through it; without a mask the compositor hides everything.
            if framesSinceMask > Self.maximumMaskAge { forgetMask() }
        }
    }

    private func updateQuality(_ quality: SegmentationQuality) {
        switch quality {
        case .balanced: segmenter.usesFastQuality = false
        case .fast: segmenter.usesFastQuality = true
        case .automatic:
            // Low Power Mode changes rarely; asking about once a second is enough.
            if framesUntilQualityCheck <= 0 {
                segmenter.usesFastQuality = prefersFastQuality()
                framesUntilQualityCheck = 30
            }
            framesUntilQualityCheck -= 1
            return
        }
        framesUntilQualityCheck = 0
    }
}
