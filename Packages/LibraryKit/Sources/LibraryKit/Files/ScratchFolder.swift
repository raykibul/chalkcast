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

    /// What `exchange` throws.
    enum ExchangeError: Error {
        /// Another file is at the destination now. It was left there, or put back.
        case notExpected
        /// As above, but the other file could not be put back. It is where the new one was, and must not be deleted.
        case stranded
    }

    /// Replaces the file at `destination`, but only if that is the `expected` one, however late another takes its place.
    ///
    /// The files are swapped in one step, and what came out is checked while both still exist. Afterwards the old file
    /// is where `file` was. The new one gets its permissions, tags and creation date.
    ///
    /// - Parameter beforeSwap: Lets tests change files at the worst moment.
    static func exchange(
        _ file: URL,
        withExpected expected: FileFacts,
        at destination: URL,
        beforeSwap: () throws -> Void = {}
    ) throws {
        guard let current = FileFacts.read(destination), current.isUnchanged(since: expected) else {
            throw ExchangeError.notExpected
        }
        copyAttributes(of: current, to: file)
        // Read now: after the swap, yet another file may be at either name.
        guard let ours = FileFacts.read(file)?.identity else { throw CocoaError(.fileNoSuchFile) }
        try beforeSwap()
        guard swap(file, destination) else {
            if errno == ENOENT { throw ExchangeError.notExpected }
            // Some external and network volumes can't swap. The gap is as short as it can be.
            guard FileFacts.read(destination)?.isUnchanged(since: expected) == true else {
                throw ExchangeError.notExpected
            }
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
            return
        }
        if FileFacts.read(file)?.isUnchanged(since: expected) == true { return }

        // It was another file. Whatever else happens to the two names meanwhile, it must not be lost.
        if !swap(file, destination) { _ = renamex_np(file.systemPath, destination.systemPath, UInt32(RENAME_EXCL)) }
        if let left = FileFacts.read(file), left.identity != ours { throw ExchangeError.stranded }
        throw ExchangeError.notExpected
    }

    private static func swap(_ first: URL, _ second: URL) -> Bool {
        renamex_np(first.systemPath, second.systemPath, UInt32(RENAME_SWAP)) == 0
    }

    /// Volumes that don't know some of these are no reason to fail.
    private static func copyAttributes(of original: FileFacts, to file: URL) {
        let flags = copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR)
        if copyfile(original.url.systemPath, file.systemPath, nil, flags) != 0 {
            log.info("Could not copy all attributes of a trimmed file")
        }
        let old = try? FileManager.default.attributesOfItem(atPath: original.path)
        var attributes: [FileAttributeKey: Any] = [.creationDate: original.created]
        attributes[.posixPermissions] = old?[.posixPermissions]
        try? FileManager.default.setAttributes(attributes, ofItemAtPath: file.systemPath)
    }
}

extension URL {
    fileprivate var systemPath: String { path(percentEncoded: false) }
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
