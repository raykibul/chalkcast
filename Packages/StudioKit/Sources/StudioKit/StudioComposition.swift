import AVFoundation

/// A timeline as AVFoundation can play and save it.
public struct StudioRender {
    public let composition: AVComposition
    /// Places each clip's picture in the frame: turned upright, scaled to fit, and centred on black.
    public let videoComposition: AVVideoComposition
    public let renderSize: CGSize
}

/// Puts a timeline together. Reading the files takes a moment, but no picture is decoded.
enum StudioComposition {
    /// Where a clip's picture starts on the composition track, and how to place it.
    struct Placement {
        var time: CMTime
        var size: CGSize
        var transform: CGAffineTransform
        var isMovie: Bool
    }

    /// The picture track of a movie and what is needed to place it.
    struct PictureTrack {
        var track: AVAssetTrack
        var timeRange: CMTimeRange
        var size: CGSize
        var transform: CGAffineTransform
        var frameRate: Float
    }

    static let timescale: CMTimeScale = 600

    static func time(_ seconds: TimeInterval) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: timescale)
    }

    /// `stills` holds a still movie for each picture on the timeline, by the picture's URL.
    static func build(_ timeline: StudioTimeline, stills: [URL: StillMovie.Made]) async throws -> sending StudioRender {
        guard !timeline.isEmpty else { throw StudioError.emptyTimeline }
        let composition = AVMutableComposition()
        guard
            let video = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
        else { throw StudioError.processingFailed }
        var sounds: [AVMutableCompositionTrack] = []
        var placements: [Placement] = []
        var frameRate: Float = 30
        var cursor = CMTime.zero
        // Where each track ends so far. Their synchronous `timeRange` is deprecated.
        var videoEnd = CMTime.zero
        var soundEnds: [CMTime] = []

        for clip in timeline.clips {
            try Task.checkCancellation()
            let length = time(clip.duration)
            switch clip.kind {
            case .movie:
                let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                let wanted = CMTimeRange(start: time(clip.sourceStart), duration: length)
                let picture = try await pictureTrack(of: asset, title: clip.title)
                try insert(picture.track, wanted, picture.timeRange, into: video, at: cursor, end: &videoEnd)
                placements.append(
                    Placement(time: cursor, size: picture.size, transform: picture.transform, isMovie: true)
                )
                frameRate = max(frameRate, picture.frameRate)

                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                for (number, sound) in audioTracks.enumerated() {
                    if number == sounds.count {
                        guard
                            let added = composition.addMutableTrack(
                                withMediaType: .audio,
                                preferredTrackID: kCMPersistentTrackID_Invalid
                            )
                        else { break }
                        sounds.append(added)
                        soundEnds.append(.zero)
                    }
                    let soundRange = try await sound.load(.timeRange)
                    try insert(sound, wanted, soundRange, into: sounds[number], at: cursor, end: &soundEnds[number])
                }
            case .image:
                guard let still = stills[clip.url] else { throw StudioError.unreadableImage(clip.title) }
                let asset = AVURLAsset(url: still.url)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw StudioError.unreadableImage(clip.title)
                }
                if videoEnd < cursor { video.insertEmptyTimeRange(CMTimeRange(start: videoEnd, end: cursor)) }
                try video.insertTimeRange(CMTimeRange(start: .zero, duration: StillMovie.length), of: track, at: cursor)
                video.scaleTimeRange(CMTimeRange(start: cursor, duration: StillMovie.length), toDuration: length)
                videoEnd = cursor + length
                placements.append(Placement(time: cursor, size: still.size, transform: .identity, isMovie: false))
            }
            cursor = cursor + length
        }

        // A movie whose picture ends before its sound leaves the track short; the rest is black.
        if videoEnd < cursor { video.insertEmptyTimeRange(CMTimeRange(start: videoEnd, end: cursor)) }

        let frame = renderSize(for: placements)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        for placement in placements {
            layer.setTransform(fit(placement.size, placement.transform, into: frame), at: placement.time)
        }
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = frame
        videoComposition.frameDuration = CMTime(value: 1, timescale: frameRate > 31 ? 60 : 30)
        videoComposition.instructions = [instruction]
        return StudioRender(composition: composition, videoComposition: videoComposition, renderSize: frame)
    }

    /// Throws `StudioError.unreadableMovie` with `title` when the movie has no picture that can be read.
    private static func pictureTrack(of asset: AVURLAsset, title: String) async throws -> PictureTrack {
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw StudioError.unreadableMovie(title)
            }
            let facts = try await track.load(.timeRange, .naturalSize, .preferredTransform, .nominalFrameRate)
            return PictureTrack(
                track: track,
                timeRange: facts.0,
                size: facts.1,
                transform: facts.2,
                frameRate: facts.3
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw StudioError.unreadableMovie(title)
        }
    }

    /// Inserts the part of `wanted` that the track has, where it belongs in the clip, after an empty stretch if the
    /// target ends earlier. `end` is where the target ends, before and after.
    private static func insert(
        _ track: AVAssetTrack,
        _ wanted: CMTimeRange,
        _ available: CMTimeRange,
        into target: AVMutableCompositionTrack,
        at time: CMTime,
        end: inout CMTime
    ) throws {
        let part = wanted.intersection(available)
        guard part.duration > .zero else { return }
        let start = time + (part.start - wanted.start)
        if end < start { target.insertEmptyTimeRange(CMTimeRange(start: end, end: start)) }
        try target.insertTimeRange(part, of: track, at: start)
        end = start + part.duration
    }

    // MARK: - Layout

    /// The size of the first movie as shown, or of the first picture if there is no movie. Even, as encoders need.
    static func renderSize(for placements: [Placement]) -> CGSize {
        guard let first = placements.first(where: \.isMovie) ?? placements.first else {
            return CGSize(width: 1920, height: 1080)
        }
        let shown = CGRect(origin: .zero, size: first.size).applying(first.transform).size
        func even(_ length: CGFloat) -> CGFloat { max(2, (length / 2).rounded() * 2) }
        return CGSize(width: even(abs(shown.width)), height: even(abs(shown.height)))
    }

    /// Turns a picture upright with its own transform, then scales it to fit `frame` and centres it.
    static func fit(_ size: CGSize, _ transform: CGAffineTransform, into frame: CGSize) -> CGAffineTransform {
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        guard shown.width > 0, shown.height > 0 else { return transform }
        let scale = min(frame.width / shown.width, frame.height / shown.height)
        return
            transform
            .concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(
                CGAffineTransform(
                    translationX: (frame.width - shown.width * scale) / 2,
                    y: (frame.height - shown.height * scale) / 2
                )
            )
    }
}
