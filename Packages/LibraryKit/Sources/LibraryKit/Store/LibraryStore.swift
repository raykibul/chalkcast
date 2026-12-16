import CoreMedia
import Foundation
import Observation
import SwiftData

/// Order of the library list. Raw values are stable, so a choice can be stored in settings.
public enum LibrarySort: String, CaseIterable, Sendable {
    case newestFirst, oldestFirst, title
}

/// What a rescan changed.
public struct RescanSummary: Equatable, Sendable {
    /// New movies found in the folder.
    public var added = 0
    /// Recordings that were renamed, moved or edited outside the app.
    public var updated = 0
    /// Recordings whose file disappeared since the last scan.
    public var missing = 0
    /// Recordings whose file came back.
    public var returned = 0
    /// Movie files that can't be opened, perhaps because they are still being copied.
    public var unreadable = 0
}

/// The list of recordings, kept in step with the files in the library folder.
///
/// The folder is the truth: every movie in it or its subfolders belongs to the library, and a recording's title is its
/// file name. The database only remembers what is slow to work out, so it can always be rebuilt by `rescan()`.
///
/// Call `rescan()` at launch and whenever the library window comes to the front; there is no folder watching.
@MainActor
@Observable
public final class LibraryStore {
    /// All recordings, newest first, including missing ones.
    public private(set) var recordings: [RecordingItem] = []
    /// Where new recordings are looked for. Set it with `changeFolder(to:)`.
    public private(set) var folder: URL

    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let thumbnailFolder: URL
    @ObservationIgnored private let moveToTrash: (URL) throws -> Void
    @ObservationIgnored private let saveContext: (ModelContext) throws -> Void
    /// Counts changes, so that a scan can tell that its picture of the library is out of date.
    @ObservationIgnored private var generation = 0

    /// Opens the library, creating the folder and the database as needed.
    ///
    /// - Parameter storeURL: The database file, or `nil` to keep the records in memory only. If opening a database
    ///   fails, starting with `nil` and a rescan still shows every recording.
    public convenience init(folder: URL, storeURL: URL?, thumbnailFolder: URL) throws {
        try self.init(folder: folder, storeURL: storeURL, thumbnailFolder: thumbnailFolder) {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    }

    /// As above, with a replacement for the Trash, so that test runs of the app don't fill the real one.
    public convenience init(
        folder: URL,
        storeURL: URL?,
        thumbnailFolder: URL,
        moveToTrash: @escaping (URL) throws -> Void
    ) throws {
        try self.init(
            folder: folder,
            storeURL: storeURL,
            thumbnailFolder: thumbnailFolder,
            saveContext: { try $0.save() },
            moveToTrash: moveToTrash
        )
    }

    /// `saveContext` is replaceable so that tests can make a save fail.
    init(
        folder: URL,
        storeURL: URL?,
        thumbnailFolder: URL,
        saveContext: @escaping (ModelContext) throws -> Void,
        moveToTrash: @escaping (URL) throws -> Void
    ) throws {
        self.folder = folder
        self.thumbnailFolder = thumbnailFolder
        self.moveToTrash = moveToTrash
        self.saveContext = saveContext
        let schema = Schema([RecordingItem.self])
        let configuration: ModelConfiguration
        if let storeURL {
            try FileManager.default.createDirectory(
                at: storeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            configuration = ModelConfiguration(schema: schema, url: storeURL, cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        }
        context = ModelContext(try ModelContainer(for: schema, configurations: configuration))
        context.autosaveEnabled = false
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try reload()
    }

    // MARK: - Reading

    /// The recordings whose title contains every word of `search`, ignoring case and accents.
    public func items(
        matching search: String = "",
        sortedBy sort: LibrarySort = .newestFirst
    ) -> [RecordingItem] {
        let words = search.split(whereSeparator: \.isWhitespace)
        let found = recordings.filter { item in
            words.allSatisfy { item.title.localizedStandardContains($0) }
        }
        switch sort {
        case .newestFirst: return found
        case .oldestFirst: return found.reversed()
        case .title:
            return found.sorted { first, second in
                let order = first.title.localizedStandardCompare(second.title)
                return order == .orderedSame ? first.date > second.date : order == .orderedAscending
            }
        }
    }

    /// A picture for the list, made on first use. Throws `LibraryError.fileMissing` for a missing recording.
    public func thumbnail(for item: RecordingItem) async throws -> URL {
        // Another recording's file may have taken the name.
        guard !item.isMissing else { throw LibraryError.fileMissing }
        let url = try await ThumbnailGenerator.thumbnail(for: item.url, in: thumbnailFolder)
        let path = url.path(percentEncoded: false)
        if contains(item), item.thumbnailPath != path {
            item.thumbnailPath = path
            try save()
        }
        return url
    }

    // MARK: - Changing

    // Rename, delete and trim first make sure that the file is still this recording's. If names or contents changed in
    // Finder since the last scan they throw `LibraryError.fileMissing` or `.fileChanged` and touch nothing; `rescan()`
    // then brings the list up to date.

    /// Adds a finished recording, leaving the file where it is. Adding a file twice returns the existing item.
    ///
    /// - Parameter date: When the recording was made. By default taken from the file name, else from the file.
    @discardableResult
    public func add(_ file: URL, date: Date? = nil) async throws -> RecordingItem {
        guard let facts = FileFacts.read(file) else { throw LibraryError.fileMissing }
        guard !facts.url.pathComponents.contains(LibraryScan.inProgressFolderName) else {
            throw LibraryError.stillRecording
        }
        if let existing = item(for: facts) { return existing }
        guard let movie = try await LibraryScan.load(facts) else { throw LibraryError.notAMovie }
        // A rescan may have found the file in the meantime.
        if let existing = item(for: facts) { return existing }
        // Renamed in Finder and not rescanned since.
        if let moved = recordings.first(where: {
            $0.fileIdentity == facts.identity && $0.fingerprint == movie.fingerprint
        }
        ), !FileFacts.exists(at: moved.url) {
            releasePath(facts.path, except: moved)
            point(moved, to: facts)
            try commit()
            return moved
        }
        releasePath(facts.path, except: nil)
        let item = insert(movie, date: date)
        try commit()
        return item
    }

    /// Renames the recording and its file.
    ///
    /// The title is made safe for a file name, and gets a suffix such as " (2)" if another file has that name, so read
    /// `item.title` afterwards. A date at the start of the file name stays.
    public func rename(_ item: RecordingItem, to title: String) throws {
        let current = try currentFile(of: item)
        let oldURL = current.url
        let newURL = RecordingFileName.availableURL(
            in: oldURL.deletingLastPathComponent(),
            stem: RecordingFileName.renamedStem(of: oldURL.lastPathComponent, to: title),
            fileExtension: oldURL.pathExtension,
            // The file itself is no obstacle, for example when only the case of a letter changes.
            isTaken: { FileFacts.exists(at: $0) && FileFacts.read($0)?.identity != current.identity }
        )
        guard newURL.lastPathComponent != oldURL.lastPathComponent else { return }
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        item.filePath = FileFacts.read(newURL)?.path ?? newURL.path(percentEncoded: false)
        releasePath(item.filePath, except: item)
        item.title = RecordingFileName.title(of: newURL.lastPathComponent)
        do {
            try commit()
        } catch {
            try? FileManager.default.moveItem(at: newURL, to: oldURL)
            throw error
        }
    }

    /// Moves the file to the Trash and removes the recording from the list.
    ///
    /// A recording that is marked `isMissing`, or whose file is gone, is only removed from the list, even if another
    /// file has its name now.
    public func delete(_ item: RecordingItem) throws {
        guard contains(item) else { throw LibraryError.fileMissing }
        if !item.isMissing, FileFacts.exists(at: item.url) { try moveToTrash(try currentFile(of: item).url) }
        if let thumbnail = item.thumbnailPath { try? FileManager.default.removeItem(atPath: thumbnail) }
        context.delete(item)
        try commit()
    }

    /// Trims the recording and replaces its file, once the new one is complete and checked.
    ///
    /// The cut-off parts are gone for good. If this throws, the recording is as it was. Once the file is replaced it no
    /// longer throws: should saving the new length to the database fail then, a later save or rescan catches up.
    /// See `Trimmer` for where a passthrough trim can start. To keep the original, use `Trimmer.trim` with a new file
    /// and `add(_:date:)`.
    @discardableResult
    public func trim(
        _ item: RecordingItem,
        keeping range: CMTimeRange,
        method: TrimMethod = .passthrough,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> TrimResult {
        let before = try currentFile(of: item)
        let scratch = try ScratchFolder(near: before.url)
        var holdsAnotherFile = false
        defer { if !holdsAnotherFile { scratch.remove() } }
        let trimmed = try await Trimmer.trim(
            before.url,
            keeping: range,
            method: method,
            to: scratch.file(extension: before.url.pathExtension),
            progress: progress
        )
        guard let movie = try await LibraryScan.load(try facts(of: trimmed.url)) else {
            throw LibraryError.verificationFailed
        }
        try Task.checkCancellation()
        guard contains(item) else { throw LibraryError.fileChanged }
        let url = item.url
        do {
            try ScratchFolder.exchange(trimmed.url, withExpected: before, at: url)
        } catch ScratchFolder.ExchangeError.stranded {
            holdsAnotherFile = !returnToLibrary(trimmed.url, named: url)
            throw LibraryError.fileChanged
        } catch is ScratchFolder.ExchangeError {
            throw LibraryError.fileChanged
        }
        // From here on nothing may throw: a caller who retries would cut the recording a second time.
        if let thumbnail = item.thumbnailPath { try? FileManager.default.removeItem(atPath: thumbnail) }
        item.thumbnailPath = nil
        if let file = FileFacts.read(url) {
            update(item, with: LibraryScan.Movie(file: file, fingerprint: movie.fingerprint, info: movie.info))
        }
        generation += 1
        do {
            // Without the usual rollback, so that the list is right and the next save includes the change.
            try saveContext(context)
        } catch {
            log.error("Saving after a trim failed: \(String(describing: type(of: error)))")
        }
        return TrimResult(url: url, plan: trimmed.plan, duration: trimmed.duration)
    }

    /// Gives a file of the user that a trim took out by mistake a free name next to where it was.
    private func returnToLibrary(_ file: URL, named original: URL) -> Bool {
        let free = RecordingFileName.availableURL(
            in: original.deletingLastPathComponent(),
            stem: original.deletingPathExtension().lastPathComponent,
            fileExtension: original.pathExtension,
            isTaken: { FileFacts.exists(at: $0) }
        )
        do {
            try FileManager.default.moveItem(at: file, to: free)
            return true
        } catch {
            log.error("A file that changed during a trim could not be moved back")
            return false
        }
    }

    /// Switches to another library folder and scans it. Recordings in the old folder stay listed while they exist.
    @discardableResult
    public func changeFolder(to folder: URL) async throws -> RescanSummary {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        generation += 1
        return try await rescan()
    }

    /// Brings the list in line with the files on disk.
    ///
    /// Renamed and moved files are recognised by file number or content, new movies are added, and recordings whose
    /// file is gone are marked `isMissing`, never removed. Throws if the folder exists but can't be read.
    @discardableResult
    public func rescan() async throws -> RescanSummary {
        while true {
            let started = generation
            let scan = try await LibraryScan.run(folder: folder, records: recordings.map(\.scanRecord))
            // Something was renamed, deleted or added meanwhile: what was read may be wrong, so read again.
            guard generation == started else { continue }
            return try apply(scan)
        }
    }

    // MARK: - Private

    private func apply(_ scan: LibraryScan) throws -> RescanSummary {
        var summary = RescanSummary(unreadable: scan.unreadable)
        for item in recordings {
            let wasMissing = item.isMissing
            let oldPath = item.filePath
            switch scan.found[item.id] {
            case .same(let file):
                point(item, to: file)
                if wasMissing { summary.returned += 1 } else if item.filePath != oldPath { summary.updated += 1 }
            case .changed(let movie):
                update(item, with: movie)
                if wasMissing { summary.returned += 1 } else { summary.updated += 1 }
            case nil:
                if !wasMissing {
                    item.isMissing = true
                    summary.missing += 1
                }
            }
        }
        for movie in scan.new { insert(movie, date: nil) }
        summary.added = scan.new.count
        if context.hasChanges { try commit() }
        return summary
    }

    @discardableResult
    private func insert(_ movie: LibraryScan.Movie, date: Date?) -> RecordingItem {
        let name = movie.file.url.lastPathComponent
        let item = RecordingItem(
            title: RecordingFileName.title(of: name),
            date: date ?? RecordingFileName.parse(name)?.date ?? movie.file.created,
            file: movie.file,
            fingerprint: movie.fingerprint,
            info: movie.info
        )
        context.insert(item)
        return item
    }

    private func update(_ item: RecordingItem, with movie: LibraryScan.Movie) {
        point(item, to: movie.file)
        item.fingerprint = movie.fingerprint
        item.duration = movie.info.duration.seconds
        item.pixelWidth = Int(movie.info.displaySize.width.rounded())
        item.pixelHeight = Int(movie.info.displaySize.height.rounded())
    }

    /// Assigns only what differs, so that an uneventful rescan neither saves nor redraws anything.
    private func point(_ item: RecordingItem, to file: FileFacts) {
        if item.filePath != file.path {
            item.filePath = file.path
            let title = RecordingFileName.title(of: file.url.lastPathComponent)
            if item.title != title { item.title = title }
        }
        if item.fileIdentity != file.identity { item.fileIdentity = file.identity }
        if item.fileSize != file.size { item.fileSize = file.size }
        if item.fileModified != file.modified { item.fileModified = file.modified }
        if item.isMissing { item.isMissing = false }
    }

    private func item(for file: FileFacts) -> RecordingItem? {
        recordings.first { !$0.isMissing && $0.fileIdentity == file.identity && $0.filePath == file.path }
    }

    private func contains(_ item: RecordingItem) -> Bool {
        recordings.contains { $0 === item }
    }

    /// The recording's file, after making sure that it is the one the record describes.
    ///
    /// The file number alone is not enough, as some disks use numbers again, and it may differ after a restore. The
    /// content decides unless nothing changed at all. An identical copy that has an entry of its own is not this one's.
    private func currentFile(of item: RecordingItem) throws -> FileFacts {
        guard contains(item), !item.isMissing else { throw LibraryError.fileMissing }
        let file = try facts(of: item.url)
        let sameFile = file.identity == item.fileIdentity
        if sameFile, file.size == item.fileSize, file.modified == item.fileModified { return file }
        let isAnothers = recordings.contains { $0 !== item && !$0.isMissing && $0.fileIdentity == file.identity }
        if !sameFile, isAnothers { throw LibraryError.fileMissing }
        if file.size == item.fileSize, (try? FileFacts.fingerprint(of: file.url)) == item.fingerprint { return file }
        throw sameFile ? LibraryError.fileChanged : LibraryError.fileMissing
    }

    /// Marks recordings as missing whose file turns out to be gone because another one now has its path.
    private func releasePath(_ path: String, except owner: RecordingItem?) {
        for item in recordings where item !== owner && !item.isMissing && item.filePath == path {
            item.isMissing = true
        }
    }

    private func facts(of url: URL) throws -> FileFacts {
        guard let facts = FileFacts.read(url) else { throw LibraryError.fileMissing }
        return facts
    }

    private func commit() throws {
        generation += 1
        try save()
        try reload()
    }

    private func save() throws {
        do {
            try saveContext(context)
        } catch {
            context.rollback()
            throw error
        }
    }

    private func reload() throws {
        recordings = try context.fetch(
            FetchDescriptor(sortBy: [SortDescriptor(\RecordingItem.date, order: .reverse), SortDescriptor(\.filePath)])
        )
    }
}

extension RecordingItem {
    fileprivate var scanRecord: LibraryScan.Record {
        LibraryScan.Record(
            known: LibraryReconciler.Known(
                id: id,
                path: filePath,
                identity: fileIdentity,
                fingerprint: fingerprint,
                size: fileSize,
                isMissing: isMissing
            ),
            modified: fileModified
        )
    }
}
