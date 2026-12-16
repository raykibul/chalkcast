import AVFoundation
import Synchronization

/// Names, places and moves recording files. Nothing here ever replaces an existing file.
enum RecordingFiles {
    static let inProgressFolderName = ".inprogress"
    private static let remuxSuffix = ".remux.mp4"

    /// In-progress files that belong to a running session, so recovery leaves them alone.
    private static let active = Mutex<Set<String>>([])

    static func inProgressFolder(in library: URL) -> URL {
        library.appending(path: inProgressFolderName, directoryHint: .isDirectory)
    }

    static func prepareFolders(in library: URL) throws {
        let folder = inProgressFolder(in: library)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw RecordingError.folderNotWritable
        }
        guard FileManager.default.isWritableFile(atPath: folder.path), access(library.path, W_OK) == 0 else {
            throw RecordingError.folderNotWritable
        }
    }

    /// "YYYY-MM-DD HH.mm – title", safe for APFS, exFAT and file servers.
    static func baseName(title: String, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(
            format: "%04d-%02d-%02d %02d.%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var clean = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        // File names may have 255 bytes; leave room for the date, a number and the extension.
        while clean.utf8.count > 180 { clean.removeLast() }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return "\(stamp) – \(clean.isEmpty ? "Lesson" : clean)"
    }

    /// Reserves a new in-progress `.mov` for a session. Pair with `release`.
    static func reserveInProgress(in library: URL, baseName: String) -> URL {
        let folder = inProgressFolder(in: library)
        return active.withLock { active in
            for name in names(baseName) {
                let url = folder.appending(path: name + ".mov")
                if !active.contains(key(url)), !FileManager.default.fileExists(atPath: url.path) {
                    active.insert(key(url))
                    return url
                }
            }
            fatalError("names is endless")
        }
    }

    static func release(_ url: URL) { _ = active.withLock { $0.remove(key(url)) } }

    static func isActive(_ url: URL) -> Bool { active.withLock { $0.contains(key(url)) } }

    /// The same for every way to write the folder's path, such as /var and /private/var.
    private static func key(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path
        let resolved = realpath(folder, nil)
        defer { free(resolved) }
        return (resolved.map { String(cString: $0) } ?? folder) + "/" + url.lastPathComponent
    }

    /// Moves `file` into `folder` as "baseName.ext", or "baseName 2.ext" and so on when taken.
    static func move(_ file: URL, into folder: URL, baseName: String) throws -> URL {
        for name in names(baseName) {
            let destination = folder.appending(path: "\(name).\(file.pathExtension)")
            if renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            switch errno {
            case EEXIST: continue
            case ENOTSUP, EINVAL:
                // Some external and network volumes have no exclusive rename.
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                try FileManager.default.moveItem(at: file, to: destination)
                return destination
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        fatalError("names is endless")
    }

    private static func names(_ baseName: String) -> some Sequence<String> {
        (1...).lazy.map { $0 == 1 ? baseName : "\(baseName) \($0)" }
    }

    /// Turns an in-progress `.mov` into a file in the library and removes it. Falls back to moving the `.mov` itself
    /// when the conversion fails; if even that fails the `.mov` stays where it is.
    static func publish(_ movie: URL, into library: URL, remux: Remuxer) async throws -> URL {
        let baseName = movie.deletingPathExtension().lastPathComponent
        let converted = movie.deletingLastPathComponent().appending(path: baseName + remuxSuffix)
        // Only ever a leftover of an interrupted conversion of this very file.
        try? FileManager.default.removeItem(at: converted)
        do {
            try await remux(movie, converted)
            let result = try move(converted, into: library, baseName: baseName)
            try? FileManager.default.removeItem(at: movie)
            return result
        } catch {
            log.error("Remux failed, keeping the mov: \(error.localizedDescription, privacy: .private)")
            try? FileManager.default.removeItem(at: converted)
            return try move(movie, into: library, baseName: baseName)
        }
    }

    static func removeConversionLeftovers(of movie: URL) {
        let name = movie.deletingPathExtension().lastPathComponent + remuxSuffix
        try? FileManager.default.removeItem(at: movie.deletingLastPathComponent().appending(path: name))
    }
}

typealias Remuxer = @Sendable (_ movie: URL, _ output: URL) async throws -> Void

/// Rewraps a movie as `.mp4` without encoding it again, and checks that nothing got lost on the way.
@Sendable func passthroughRemux(_ movie: URL, to output: URL) async throws {
    let asset = AVURLAsset(url: movie)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        throw CocoaError(.fileWriteUnknown)
    }
    export.shouldOptimizeForNetworkUse = true
    try await export.export(to: output, as: .mp4)

    let result = AVURLAsset(url: output)
    let (before, after) = try await (asset.load(.duration, .tracks), result.load(.duration, .tracks))
    guard before.1.count == after.1.count, abs(before.0.seconds - after.0.seconds) < 0.5 else {
        throw CocoaError(.fileWriteUnknown)
    }
}
