import CoreVideo
import Foundation

/// Everything that happens to one frame between the camera and the consumers. Used from the pipeline queue only.
final class FrameProcessor {
    struct Settings: Equatable, Sendable {
        var effect: BackgroundEffect = .none
        var isMirrored = false
        var quality: SegmentationQuality = .automatic
    }

    struct Output {
        var pixelBuffer: CVPixelBuffer?
        var duration: Duration
        var reusedMask: Bool
    }

    /// One frame at 30 fps. A slower frame makes the next one reuse its mask (spec 7.2).
    static let frameBudget = Duration.milliseconds(33)

    private let segmenter: any PersonSegmenting
    private let now: () -> ContinuousClock.Instant
    private let prefersFastQuality: () -> Bool
    private let smoother = MaskSmoother()
    private let compositor = EffectCompositor()
    private var skipsNextMask = false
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
        smoother.reset()
        skipsNextMask = false
        framesUntilQualityCheck = 0
    }

    func process(_ picture: CVPixelBuffer, settings: Settings) -> Output {
        let start = now()
        var reusedMask = false
        if settings.effect.needsMask {
            if skipsNextMask, smoother.mask != nil {
                reusedMask = true
            } else {
                updateQuality(settings.quality)
                updateMask(for: picture)
            }
        } else if smoother.mask != nil {
            // A mask from before the effect was off would be in the wrong place when it is switched on again.
            smoother.reset()
        }
        let result = compositor.render(
            picture,
            mask: smoother.mask,
            effect: settings.effect,
            mirrored: settings.isMirrored
        )
        let duration = now() - start
        // Only ever one frame in a row, so the outline keeps following the person on a slow Mac.
        skipsNextMask = settings.effect.needsMask && !reusedMask && duration > Self.frameBudget
        return Output(pixelBuffer: result, duration: duration, reusedMask: reusedMask)
    }

    private func updateMask(for picture: CVPixelBuffer) {
        do {
            smoother.update(with: try segmenter.mask(for: picture))
        } catch {
            // Keep the previous mask; without one the frame counts as empty.
            log.error("Segmentation failed: \(error.localizedDescription, privacy: .public)")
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
