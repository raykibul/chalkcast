import CryptoKit
import Foundation

/// What the file system says about a file, enough to recognise it again later.
struct FileFacts: Equatable, Sendable {
    /// Canonical path: symlinks resolved, with the case and Unicode form stored on disk.
    var path: String
    /// Volume and file number. Survives renames and moves within a volume, but not copies or replacement.
    var identity: String
    var size: Int64
    var modified: Date
    var created: Date

    var url: URL { URL(filePath: path, directoryHint: .notDirectory) }

    /// Whether this is the same file with the same content, perhaps under another name.
    func isUnchanged(since earlier: FileFacts) -> Bool {
        identity == earlier.identity && size == earlier.size && modified == earlier.modified
    }

    /// Returns `nil` if there is no regular file at `url`.
    static func read(_ url: URL) -> FileFacts? {
        var url = url
        url.removeAllCachedResourceValues()
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey, .canonicalPathKey, .volumeUUIDStringKey, .fileSizeKey, .contentModificationDateKey,
            .creationDateKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
            let number = attributes[.systemFileNumber] as? UInt64
        else { return nil }
        let modified = values.contentModificationDate ?? .distantPast
        return FileFacts(
            path: values.canonicalPath ?? url.path(percentEncoded: false),
            identity: "\(values.volumeUUIDString ?? "unknown")/\(number)",
            size: Int64(values.fileSize ?? 0),
            modified: modified,
            created: values.creationDate ?? modified
        )
    }

    static func exists(at url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))) != nil
    }

    /// A hash of the file's size, beginning and end.
    ///
    /// A movie's index sits at one end of the file, so this tells recordings apart without reading gigabytes, and it
    /// still matches after the file was copied to another disk or restored from a backup.
    static func fingerprint(of url: URL) throws -> String {
        let sampleSize: UInt64 = 64 * 1024
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        var hash = SHA256()
        hash.update(data: Data("\(size)".utf8))
        try handle.seek(toOffset: 0)
        hash.update(data: try handle.read(upToCount: Int(sampleSize)) ?? Data())
        try handle.seek(toOffset: size > sampleSize ? size - sampleSize : 0)
        hash.update(data: try handle.read(upToCount: Int(sampleSize)) ?? Data())
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
