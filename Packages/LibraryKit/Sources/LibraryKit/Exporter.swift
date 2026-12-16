import AVFoundation

/// Quality choices when exporting a recording.
public enum ExportPreset: String, CaseIterable, Sendable {
    /// Same picture as the recording, not re-encoded.
    case original
    /// Fits 1920 × 1080 (or 1080 × 1920 when upright), H.264.
    case hd1080 = "1080p"
    /// Fits 1280 × 720, H.264 at a low bit rate: small enough for messaging apps.
    case hd720 = "720p"

    /// Longest and shortest side the picture has to fit.
    var limits: (long: CGFloat, short: CGFloat)? {
        switch self {
        case .original: nil
        case .hd1080: (1920, 1080)
        case .hd720: (1280, 720)
        }
    }

    var maximumBitRate: Int {
        switch self {
        case .original: .max
        case .hd1080: 7_000_000
        case .hd720: 1_500_000
        }
    }

    /// The size after scaling `size` down to fit, keeping its shape. Never larger than `size`.
    func fittedSize(_ size: CGSize) -> CGSize {
        guard let limits else { return size }
        let scale = min(
            1,
            limits.long / max(size.width, size.height),
            limits.short / min(size.width, size.height)
        )
        return VideoTraits.evenSize(CGSize(width: size.width * scale, height: size.height * scale))
    }

    /// The preset's bit rate, or less if the source has less to give, so a small file doesn't grow.
    /// H.264 needs about 1.75 times the bits of HEVC for the same picture.
    func bitRate(sourceBitRate: Int, sourceIsHEVC: Bool) -> Int {
        let equivalent = Int(Double(sourceBitRate) * (sourceIsHEVC ? 1.75 : 1))
        return min(maximumBitRate, max(equivalent, 300_000))
    }
}

/// Writes a copy of a recording for use elsewhere.
///
/// Every export is an MP4 with at most one audio track. Recordings keep microphone and system audio apart, but
/// messaging apps and most players play only the first track, so exports mix them.
public enum Exporter {
    /// Exports `movie` to `destination` (use the extension `mp4`), replacing a file that is already there: a save panel
    /// has asked about that.
    ///
    /// The file appears only once it is complete and checked. Cancel the calling task to stop; nothing is left behind.
    /// `progress` runs from 0 to 1 and is called off the main thread.
    public static func export(
        _ movie: URL,
        preset: ExportPreset,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws {
        try requireDifferentFiles(movie, destination)
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let info = try await MovieInfo.load(asset)
        let range = CMTimeRange(start: .zero, duration: info.duration)

        let scratch = try ScratchFolder(near: destination)
        defer { scratch.remove() }
        let file = scratch.file(extension: "mp4")
        if preset == .original, info.audioTrackCount < 2 {
            if movie.pathExtension.lowercased() == "mp4" {
                try await FileCopy.copy(movie, to: file, progress: progress)
            } else {
                try await PassthroughExport.run(asset, range: range, to: file, progress: progress)
            }
        } else {
            let video = try await VideoTraits.load(asset)
            let treatment: Transcoder.Video =
                preset == .original
                ? .copy
                : .encode(
                    size: preset.fittedSize(video.size),
                    bitRate: preset.bitRate(sourceBitRate: video.bitRate, sourceIsHEVC: video.isHEVC),
                    codec: .h264
                )
            try await Transcoder.run(
                asset,
                range: range,
                video: treatment,
                audio: .mixed,
                to: file,
                progress: progress
            )
        }
        _ = try await MovieInfo.verify(file, duration: info.duration, audioTracks: min(info.audioTrackCount, 1))
        try Task.checkCancellation()
        try ScratchFolder.place(file, at: destination)
        progress(1)
    }

    /// A file name to offer in a save panel, such as "2026-12-17 09.30 – Algebra (720p).mp4".
    public static func suggestedFileName(for movie: URL, preset: ExportPreset) -> String {
        let name = movie.deletingPathExtension().lastPathComponent
        return preset == .original ? "\(name).mp4" : "\(name) (\(preset.rawValue)).mp4"
    }

    static func requireDifferentFiles(_ source: URL, _ destination: URL) throws {
        guard let source = FileFacts.read(source) else { throw LibraryError.fileMissing }
        if FileFacts.read(destination)?.identity == source.identity { throw LibraryError.destinationIsSource }
    }
}
