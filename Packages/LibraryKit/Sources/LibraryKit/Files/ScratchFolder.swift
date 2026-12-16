import Foundation

/// A temporary folder on the same volume as a destination, so a finished file can be moved into place in one step.
struct ScratchFolder: Sendable {
    let url: URL

    init(near destination: URL) throws {
        url = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination.deletingLastPathComponent(),
            create: true
        )
    }

    func file(extension fileExtension: String) -> URL {
        url.appending(path: "\(UUID().uuidString).\(fileExtension)", directoryHint: .notDirectory)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Moves a finished file to its destination, replacing what is there.
    static func place(_ file: URL, at destination: URL) throws {
        if FileFacts.exists(at: destination) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
        } else {
            try FileManager.default.moveItem(at: file, to: destination)
        }
    }
}

enum FileCopy {
    /// Copies a file: instantly where the volume can share the data, otherwise in pieces with progress and cancellation.
    static func copy(_ source: URL, to destination: URL, progress: @Sendable (Double) -> Void) async throws {
        if clonefile(source.path(percentEncoded: false), destination.path(percentEncoded: false), 0) == 0 { return }
        try await copyInPieces(source, to: destination, progress: progress)
    }

    static func copyInPieces(
        _ source: URL,
        to destination: URL,
        pieceSize: Int = 4 << 20,
        progress: @Sendable (Double) -> Void
    ) async throws {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let total = try reader.seekToEnd()
        try reader.seek(toOffset: 0)
        try Data().write(to: destination, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: destination)
        defer { try? writer.close() }
        var copied: UInt64 = 0
        while let piece = try reader.read(upToCount: pieceSize), !piece.isEmpty {
            try Task.checkCancellation()
            try writer.write(contentsOf: piece)
            copied += UInt64(piece.count)
            progress(total == 0 ? 1 : Double(copied) / Double(total))
            await Task.yield()
        }
        try writer.synchronize()
    }
}
