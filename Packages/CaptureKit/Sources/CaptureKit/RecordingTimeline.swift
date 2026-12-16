import CoreMedia

/// Maps the source's clock to time in the file. Each stretch between start or resume and pause or stop is a segment;
/// segments follow each other in the file without gaps, for every track alike.
struct RecordingTimeline {
    struct Segment {
        var sourceStart: CMTime
        var sourceEnd: CMTime?
        var fileStart: CMTime
    }

    /// The part of a sample that falls inside one segment.
    struct Piece: Equatable {
        var segment: Int
        var sourceStart: CMTime
        var sourceEnd: CMTime
        var fileStart: CMTime
    }

    private(set) var segments: [Segment] = []

    var isOpen: Bool { segments.last.map { $0.sourceEnd == nil } ?? false }

    mutating func open(at time: CMTime) {
        guard !isOpen else { return }
        // Segments never overlap, so file time cannot run backwards.
        let start = max(time, segments.last?.sourceEnd ?? time)
        segments.append(Segment(sourceStart: start, fileStart: duration(at: start)))
    }

    mutating func close(at time: CMTime) {
        guard isOpen, let last = segments.indices.last else { return }
        segments[last].sourceEnd = max(time, segments[last].sourceStart)
    }

    /// Recorded time when the source clock shows `time`.
    func duration(at time: CMTime) -> CMTime {
        guard let last = segments.last else { return .zero }
        return last.fileStart + (max(last.sourceEnd ?? time, last.sourceStart) - last.sourceStart)
    }

    /// nil when nothing was being recorded at `time`.
    func fileTime(for time: CMTime) -> CMTime? {
        for segment in segments.reversed() where time >= segment.sourceStart {
            if let end = segment.sourceEnd, time >= end { return nil }
            return segment.fileStart + (time - segment.sourceStart)
        }
        return nil
    }

    /// Cuts `start ..< end` to what was being recorded, in time order.
    func pieces(from start: CMTime, to end: CMTime) -> [Piece] {
        var result: [Piece] = []
        for (index, segment) in segments.enumerated().reversed() {
            let from = max(start, segment.sourceStart)
            let to = min(end, segment.sourceEnd ?? end)
            if from < to {
                let fileStart = segment.fileStart + (from - segment.sourceStart)
                result.append(Piece(segment: index, sourceStart: from, sourceEnd: to, fileStart: fileStart))
            }
            if segment.sourceStart <= start { break }
        }
        return result.reversed()
    }
}
