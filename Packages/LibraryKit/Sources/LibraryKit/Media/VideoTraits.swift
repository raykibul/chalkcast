import AVFoundation

/// What an encoder needs to know about the source video.
struct VideoTraits: Sendable {
    /// Stored size, before rotation.
    var size: CGSize
    var bitRate: Int
    var isHEVC: Bool

    static func load(_ asset: AVURLAsset) async throws -> VideoTraits {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LibraryError.notAMovie }
        let (size, rate, formats) = try await track.load(.naturalSize, .estimatedDataRate, .formatDescriptions)
        return VideoTraits(
            size: size,
            bitRate: Int(rate),
            isHEVC: formats.first?.mediaSubType == .hevc
        )
    }

    /// Encoders need even dimensions.
    static func evenSize(_ size: CGSize) -> CGSize {
        func even(_ length: CGFloat) -> CGFloat { max(2, (length / 2).rounded() * 2) }
        return CGSize(width: even(size.width), height: even(size.height))
    }
}
