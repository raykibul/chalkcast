import CoreGraphics
import CoreMedia
import LibraryKit

/// The part of a recording between the two trim handles, in seconds.
struct TrimSelection: Equatable {
    let duration: TimeInterval
    private(set) var start: TimeInterval = 0
    private(set) var end: TimeInterval

    /// What has to remain between the handles.
    var shortest: TimeInterval { min(1, duration) }
    var isTrimmed: Bool { start > 0 || end < duration }

    init(duration: TimeInterval) {
        self.duration = duration
        end = duration
    }

    /// Stops at the beginning and at a second before the end handle.
    mutating func moveStart(to time: TimeInterval) {
        start = min(max(0, time), end - shortest)
        if start < 0.05 { start = 0 }
    }

    mutating func moveEnd(to time: TimeInterval) {
        end = max(min(duration, time), start + shortest)
        if duration - end < 0.05 { end = duration }
    }

    /// An untouched end reaches beyond the recording, so that rounding never costs the last picture.
    var timeRange: CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end < duration ? end : duration + 1, preferredTimescale: 600)
        )
    }
}

/// Maps times to positions on the strip. The handles lie outside the part they keep, like brackets.
struct TimelineGeometry: Equatable {
    static let handleWidth: CGFloat = 14

    var width: CGFloat
    var duration: TimeInterval

    var strip: ClosedRange<CGFloat> { Self.handleWidth...max(Self.handleWidth + 1, width - Self.handleWidth) }

    func x(of time: TimeInterval) -> CGFloat {
        guard duration > 0 else { return strip.lowerBound }
        return strip.lowerBound + (strip.upperBound - strip.lowerBound) * min(max(time / duration, 0), 1)
    }

    func time(at x: CGFloat) -> TimeInterval {
        min(max((x - strip.lowerBound) / (strip.upperBound - strip.lowerBound), 0), 1) * duration
    }
}

/// Explains in words what a trim will really keep.
struct TrimDescription: Equatable {
    var kept: String
    /// Set when a quick cut keeps noticeably more than was chosen.
    var extra: String?

    init(_ plan: TrimPlan) {
        let range = plan.keptRange
        kept =
            "Keeps \(TimeText.clock(range.start.seconds, tenths: true)) – "
            + "\(TimeText.clock(range.end.seconds, tenths: true)) (\(TimeText.spoken(range.duration.seconds, tenths: true)))"
        guard Self.isNoticeable(plan.extraAtStart) else { return }
        extra =
            "A quick cut can't start exactly at \(TimeText.clock(plan.requestedRange.start.seconds, tenths: true)). "
            + "It also keeps the \(TimeText.spoken(plan.extraAtStart, tenths: true)) before."
    }

    static func isNoticeable(_ extra: TimeInterval) -> Bool { extra >= 0.1 }
}
