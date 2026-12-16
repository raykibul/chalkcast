import AVFoundation

/// How a trim treats the video.
public enum TrimMethod: String, CaseIterable, Sendable {
    /// Copies the video untouched: takes seconds and loses no quality, but can only start on a keyframe.
    case passthrough
    /// Encodes the kept part again: starts exactly where asked, but is slow and costs a little quality.
    case reencode
}

/// What a trim will keep. Show `keptRange`, not the request, as the result.
public struct TrimPlan: Equatable, Sendable {
    public let method: TrimMethod
    /// The range asked for, limited to the recording.
    public let requestedRange: CMTimeRange
    /// The range the new file will hold, in the original's time.
    public let keptRange: CMTimeRange

    /// Seconds kept before the requested start. Zero when the cut is exact.
    public var extraAtStart: TimeInterval { max(0, (requestedRange.start - keptRange.start).seconds) }

    public init(method: TrimMethod, requestedRange: CMTimeRange, keptRange: CMTimeRange) {
        self.method = method
        self.requestedRange = requestedRange
        self.keptRange = keptRange
    }
}

public struct TrimResult: Equatable, Sendable {
    public let url: URL
    public let plan: TrimPlan
    /// Length measured in the finished file.
    public let duration: TimeInterval
}

/// Cuts the beginning and end off a recording.
///
/// Video can only be copied from a keyframe onwards. When the requested start falls between keyframes, a passthrough
/// trim starts at the keyframe **before** it, so nothing the teacher wanted is lost.
/// `plan(for:keeping:method:)` tells how much extra that keeps; offer `.reencode` if it is too much.
/// Both methods keep all audio tracks separate.
///
/// AVFoundation could also copy from the keyframe and mark the extra part as hidden. That looks exact in QuickTime, but
/// some players ignore the mark, and what the teacher cut away would still be in the file they share.
public enum Trimmer {
    /// A start this little before a keyframe counts as on it, so rounding in a slider doesn't cost a whole interval.
    private static let keyframeTolerance = CMTime(value: 1, timescale: 100)
    private static let shortestResult = CMTime(value: 1, timescale: 10)

    /// Works out what a trim would keep, without writing anything. Quick enough to call when a drag ends.
    public static func plan(
        for movie: URL,
        keeping range: CMTimeRange,
        method: TrimMethod = .passthrough
    ) async throws -> TrimPlan {
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let info = try await MovieInfo.load(asset)
        return try await plan(for: asset, info: info, keeping: range, method: method)
    }

    /// Writes the kept part of `movie` to `destination`, which must have the same extension and is replaced if it exists.
    ///
    /// The file appears only once it is complete and checked. Cancel the calling task to stop; nothing is left behind.
    public static func trim(
        _ movie: URL,
        keeping range: CMTimeRange,
        method: TrimMethod = .passthrough,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> TrimResult {
        try Exporter.requireDifferentFiles(movie, destination)
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let info = try await MovieInfo.load(asset)
        let plan = try await plan(for: asset, info: info, keeping: range, method: method)

        let scratch = try ScratchFolder(near: destination)
        defer { scratch.remove() }
        let file = scratch.file(extension: destination.pathExtension)
        switch method {
        case .passthrough:
            try await PassthroughExport.run(asset, range: plan.keptRange, to: file, progress: progress)
        case .reencode:
            let video = try await VideoTraits.load(asset)
            try await Transcoder.run(
                asset,
                range: plan.keptRange,
                video: .encode(
                    size: VideoTraits.evenSize(video.size),
                    bitRate: max(Int(Double(video.bitRate) * 1.2), 1_000_000),
                    codec: video.isHEVC ? .hevc : .h264
                ),
                audio: .separate,
                to: file,
                progress: progress
            )
        }
        let result = try await MovieInfo.verify(
            file,
            duration: plan.keptRange.duration,
            audioTracks: info.audioTrackCount
        )
        try Task.checkCancellation()
        try ScratchFolder.place(file, at: destination)
        progress(1)
        return TrimResult(url: destination, plan: plan, duration: result.duration.seconds)
    }

    private static func plan(
        for asset: AVURLAsset,
        info: MovieInfo,
        keeping range: CMTimeRange,
        method: TrimMethod
    ) async throws -> TrimPlan {
        let requested = range.intersection(CMTimeRange(start: .zero, duration: info.duration))
        guard requested.isValid, requested.duration >= shortestResult else { throw LibraryError.emptyRange }
        var start = requested.start
        if method == .passthrough, start > .zero {
            start = try await keyframe(in: asset, atOrBefore: start + keyframeTolerance)
        }
        return TrimPlan(
            method: method,
            requestedRange: requested,
            keptRange: CMTimeRange(start: start, end: requested.end)
        )
    }

    private static func keyframe(in asset: AVURLAsset, atOrBefore time: CMTime) async throws -> CMTime {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LibraryError.notAMovie }
        // Sample times are in the track's own time; its edit list maps them to the movie's time.
        let segment = try await track.load(.segments)
            .last { !$0.isEmpty && $0.timeMapping.target.start <= time }
        guard let mapping = segment?.timeMapping else { return .zero }
        let offset = mapping.target.start - mapping.source.start
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time - offset) else {
            throw LibraryError.needsReencoding
        }
        while !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue || cursor.presentationTimeStamp + offset > time {
            guard cursor.stepInDecodeOrder(byCount: -1) == -1 else { return mapping.target.start }
        }
        return max(cursor.presentationTimeStamp + offset, mapping.target.start)
    }
}
