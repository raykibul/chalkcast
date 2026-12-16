import Foundation

/// Reads the library folder off the main actor and works out what changed.
struct LibraryScan: Sendable {
    struct Record: Sendable {
        var known: LibraryReconciler.Known
        var modified: Date
    }

    /// A movie with everything a record needs.
    struct Movie: Sendable {
        var file: FileFacts
        var fingerprint: String
        var info: MovieInfo
    }

    enum Finding: Sendable {
        /// Same content; the path or identity may be new.
        case same(FileFacts)
        case changed(Movie)
    }

    var found: [UUID: Finding] = [:]
    var new: [Movie] = []
    /// Movie files that could not be opened, for example because they are still being copied.
    var unreadable = 0

    static let inProgressFolderName = ".inprogress"
    private static let movieExtensions: Set<String> = ["mp4", "mov", "m4v"]

    static func run(folder: URL, records: [Record]) async throws -> LibraryScan {
        var files = try movieFiles(in: folder)
        // Recordings stay in the library after the folder setting changes, as long as their files exist.
        let listed = Set(files.map(\.path))
        var seen = listed
        for record in records where !seen.contains(record.known.path) {
            // Several records can have the same path, but only one of them can have the file.
            if let file = FileFacts.read(URL(filePath: record.known.path, directoryHint: .notDirectory)),
                seen.insert(file.path).inserted
            {
                files.append(file)
            }
        }

        let outcome = LibraryReconciler.match(records.map(\.known), with: files) {
            try? FileFacts.fingerprint(of: $0.url)
        }
        var scan = LibraryScan()
        for record in records {
            guard let file = outcome.matches[record.known.id] else { continue }
            let untouched = file.size == record.known.size && file.modified == record.modified
            if untouched || (try? FileFacts.fingerprint(of: file.url)) == record.known.fingerprint {
                scan.found[record.known.id] = .same(file)
            } else if let movie = try await load(file) {
                scan.found[record.known.id] = .changed(movie)
            } else {
                // Present but not readable right now. Keep what is known; a later scan looks again.
                var stale = file
                stale.modified = record.modified
                stale.size = record.known.size
                scan.found[record.known.id] = .same(stale)
            }
        }
        for file in outcome.unclaimed where listed.contains(file.path) {
            if let movie = try await load(file) { scan.new.append(movie) } else { scan.unreadable += 1 }
        }
        return scan
    }

    static func load(_ file: FileFacts) async throws -> Movie? {
        try Task.checkCancellation()
        do {
            let info = try await MovieInfo.load(file.url)
            return Movie(file: file, fingerprint: try FileFacts.fingerprint(of: file.url), info: info)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Movies in the folder and its subfolders. Hidden items, including `.inprogress/`, and packages are left out.
    private static func movieFiles(in folder: URL) throws -> [FileFacts] {
        guard FileFacts.exists(at: folder) else { return [] }
        // Throws if the folder can't be read, which must not look like an empty folder.
        _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        var files: [FileFacts] = []
        while let url = enumerator?.nextObject() as? URL {
            guard movieExtensions.contains(url.pathExtension.lowercased()), let file = FileFacts.read(url) else {
                continue
            }
            files.append(file)
        }
        return files.sorted { $0.path < $1.path }
    }
}
