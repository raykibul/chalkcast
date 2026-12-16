import AppKit
import ImageIO
import LibraryKit

/// Pictures for the library grid, decoded off the main thread and kept while there is memory.
@MainActor
final class ThumbnailLoader {
    private let cache = NSCache<NSString, NSImage>()

    init() { cache.countLimit = 300 }

    /// The picture if it is at hand.
    func cached(_ recording: RecordingSummary) -> NSImage? {
        recording.thumbnailPath.flatMap { cache.object(forKey: $0 as NSString) }
    }

    /// Makes the picture if needed. Nil if the movie cannot be read.
    func load(_ id: UUID, from store: LibraryStore) async -> NSImage? {
        guard let item = store.recordings.first(where: { $0.id == id }), !item.isMissing,
            let url = try? await store.thumbnail(for: item)
        else { return nil }
        let key = url.path(percentEncoded: false) as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let picture = await Self.decode(url) else { return nil }
        let image = NSImage(cgImage: picture, size: .zero)
        cache.setObject(image, forKey: key)
        return image
    }

    private nonisolated static func decode(_ url: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}
