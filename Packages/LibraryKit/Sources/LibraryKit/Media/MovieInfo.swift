import AVFoundation

/// The properties of a movie file that the library needs.
struct MovieInfo: Sendable {
    var duration: CMTime
    /// Picture size as shown, after rotation.
    var displaySize: CGSize
    var audioTrackCount: Int
    /// When the video starts. Later than zero in some movies from other apps, whose sound starts first.
    var firstPicture: CMTime

    static func load(_ url: URL) async throws -> MovieInfo {
        try await load(AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
    }

    /// Throws `LibraryError.notAMovie` if the file has no readable video, such as one that is still being copied.
    static func load(_ asset: AVURLAsset) async throws -> MovieInfo {
        do {
            let (duration, playable) = try await asset.load(.duration, .isPlayable)
            guard playable, duration.isNumeric, duration > .zero,
                let video = try await asset.loadTracks(withMediaType: .video).first
            else { throw LibraryError.notAMovie }
            let (size, transform, segments) = try await video.load(.naturalSize, .preferredTransform, .segments)
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            return MovieInfo(
                duration: duration,
                displaySize: shown.size,
                audioTrackCount: try await asset.loadTracks(withMediaType: .audio).count,
                firstPicture: segments.first { !$0.isEmpty }?.timeMapping.target.start ?? .zero
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryError.notAMovie
        }
    }

    /// Checks a file this package just wrote: length, tracks, and that its first and last pictures decode.
    static func verify(_ url: URL, duration expected: CMTime, audioTracks: Int) async throws -> MovieInfo {
        do {
            let info = try await load(url)
            guard abs((info.duration - expected).seconds) < 0.25, info.audioTrackCount == audioTracks else {
                throw LibraryError.verificationFailed
            }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.maximumSize = CGSize(width: 64, height: 64)
            generator.requestedTimeToleranceAfter = .zero
            _ = try await generator.image(at: info.firstPicture)
            _ = try await generator.image(at: info.duration)
            return info
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.error("A new movie failed verification: \(String(describing: type(of: error)))")
            throw LibraryError.verificationFailed
        }
    }
}

extension AVFileType {
    init(forExtensionOf url: URL) {
        switch url.pathExtension.lowercased() {
        case "mov", "qt": self = .mov
        case "m4v": self = .m4v
        default: self = .mp4
        }
    }
}
