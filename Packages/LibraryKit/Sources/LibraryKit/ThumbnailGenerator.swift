import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Makes still pictures of recordings and keeps them in a cache folder.
public enum ThumbnailGenerator {
    /// Returns a JPEG showing `movie`, making it on first use.
    ///
    /// Recordings often start on an empty board or a black screen, so the first picture that shows something is used;
    /// if all are blank, the first one. The cache is keyed by the movie's content: it survives renames, a trimmed
    /// recording gets a new picture, and the folder may be emptied at any time.
    public static func thumbnail(for movie: URL, in folder: URL, maxPixelSize: Int = 640) async throws -> URL {
        guard FileFacts.exists(at: movie) else { throw LibraryError.fileMissing }
        let key = try FileFacts.fingerprint(of: movie).prefix(32)
        let url = folder.appending(path: "\(key)-\(maxPixelSize).jpg", directoryHint: .notDirectory)
        if FileFacts.exists(at: url) { return url }

        let image = try await representativeImage(of: movie, maxPixelSize: maxPixelSize)
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LibraryError.processingFailed
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw LibraryError.processingFailed }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (data as Data).write(to: url, options: .atomic)
        return url
    }

    private static func representativeImage(of movie: URL, maxPixelSize: Int) async throws -> CGImage {
        let asset = AVURLAsset(url: movie)
        let info = try await MovieInfo.load(asset)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        // Tight, because recordings can go many seconds without a keyframe to jump to.
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)

        // Doubling reaches far into a long lesson in a dozen steps.
        let later = sequence(first: 0.5, next: { $0 * 2 }).prefix { $0 < info.duration.seconds }
        let times = [info.firstPicture] + later.map { CMTime(seconds: $0, preferredTimescale: 600) }
        var fallback: CGImage?
        for time in times {
            try Task.checkCancellation()
            guard let image = try? await generator.image(at: time).image else { continue }
            if !isBlank(image) { return image }
            fallback = fallback ?? image
        }
        guard let fallback else { throw LibraryError.notAMovie }
        return fallback
    }

    /// Whether the picture is practically one flat colour.
    static func isBlank(_ image: CGImage) -> Bool {
        let side = 64
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: side,
                    height: side,
                    bitsPerComponent: 8,
                    bytesPerRow: side,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn, let darkest = pixels.min(), let brightest = pixels.max() else { return false }
        // Compression noise stays within a few levels; a thin pen stroke makes a far bigger difference.
        return brightest - darkest < 12
    }
}
