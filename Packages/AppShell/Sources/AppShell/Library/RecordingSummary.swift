import Foundation
import LibraryKit

/// A copy of what the windows show of a recording. Views never hold a `RecordingItem`, which must not be touched once
/// it has been deleted.
struct RecordingSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var date: Date
    var duration: TimeInterval
    var isMissing: Bool
    var url: URL
    var pixelWidth: Int
    var pixelHeight: Int
    var fileSize: Int64
    /// Changes when the picture may have changed.
    var thumbnailPath: String?

    @MainActor
    init(_ item: RecordingItem) {
        id = item.id
        title = item.title
        date = item.date
        duration = item.duration
        isMissing = item.isMissing
        url = item.url
        pixelWidth = item.pixelWidth
        pixelHeight = item.pixelHeight
        fileSize = item.fileSize
        thumbnailPath = item.thumbnailPath
    }

    var dateText: String { date.formatted(date: .abbreviated, time: .shortened) }

    var detailText: String {
        [
            dateText, TimeText.clock(duration), "\(pixelWidth) × \(pixelHeight)",
            fileSize.formatted(.byteCount(style: .file)),
        ].joined(separator: "  ·  ")
    }

    var spokenText: String {
        isMissing
            ? "\(title), file missing, \(dateText)" : "\(title), \(TimeText.spoken(duration)), \(dateText)"
    }
}

enum TimeText {
    /// "0:42" or "1:02:03", and "0:42.5" with tenths. Rounds down, as clocks do.
    static func clock(_ seconds: TimeInterval, tenths: Bool = false) -> String {
        // The small addition keeps 0.3, stored as 0.2999…, from showing as 0.2.
        let total = Int((max(0, seconds.isFinite ? seconds : 0) * 10 + 0.001).rounded(.down))
        let (hours, minutes, rest) = (total / 36_000, total / 600 % 60, total / 10 % 60)
        let twoDigits = { (value: Int) in value < 10 ? "0\(value)" : "\(value)" }
        let clock =
            hours > 0
            ? "\(hours):\(twoDigits(minutes)):\(twoDigits(rest))" : "\(minutes):\(twoDigits(rest))"
        return tenths ? "\(clock).\(total % 10)" : clock
    }

    /// "1 minute, 12 seconds", for VoiceOver and sentences.
    static func spoken(_ seconds: TimeInterval, tenths: Bool = false) -> String {
        let precise = tenths && seconds < 60
        return Duration.seconds(max(0, seconds)).formatted(
            .units(
                allowed: [.hours, .minutes, .seconds],
                width: .wide,
                fractionalPart: precise ? .show(length: 1) : .hide(rounded: .down)
            )
        )
    }
}
