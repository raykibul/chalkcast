import AVFoundation
import Foundation
import Testing

@testable import LibraryKit

@MainActor
@Suite(.serialized) struct LibraryStoreTests {
    private let root: TemporaryFolder
    private let library: URL
    private let trash: URL
    private let store: LibraryStore
    private let files = FileManager.default

    init() throws {
        root = try TemporaryFolder()
        library = root("Library")
        trash = root("Trash")
        try files.createDirectory(at: trash, withIntermediateDirectories: true)
        store = try Self.makeStore(root, storeURL: nil)
    }

    private static func makeStore(_ root: TemporaryFolder, storeURL: URL?) throws -> LibraryStore {
        let trash = root("Trash")
        return try LibraryStore(folder: root("Library"), storeURL: storeURL, thumbnailFolder: root("Thumbnails")) {
            try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
        }
    }

    /// Each movie gets its own length, so that contents differ.
    @discardableResult
    private func movie(_ name: String, frames: Int = 5, in folder: URL? = nil) async throws -> URL {
        try await TestMovie(frameCount: frames).write(to: (folder ?? library).appending(path: name))
    }

    private func move(_ from: String, _ to: String) throws {
        try files.moveItem(at: library.appending(path: from), to: library.appending(path: to))
    }

    /// Recordings can't leave the main actor, so closures that only care about success or failure use this.
    private func add(_ url: URL) async throws { try await store.add(url) }

    private func exists(_ name: String) -> Bool {
        files.fileExists(atPath: library.appending(path: name).path(percentEncoded: false))
    }

    // MARK: Adding

    @Test func addReadsTheMovie() async throws {
        let url = try await movie("2025-12-18 09.30 – Algebra.mp4", frames: 30)
        let item = try await store.add(url)
        #expect(item.title == "Algebra")
        #expect(item.date == RecordingFileName.parse(url.lastPathComponent)?.date)
        #expect(abs(item.duration - 1) < 0.05)
        #expect((item.pixelWidth, item.pixelHeight) == (320, 180))
        #expect(item.fileSize > 0)

        #expect(try await store.add(url) === item)
        #expect(try await store.rescan() == RescanSummary())
        #expect(store.recordings.count == 1)
    }

    @Test func addRejectsWhatIsNotARecording() async throws {
        let junk = library.appending(path: "junk.mp4")
        try Data("x".utf8).write(to: junk)
        await #expect(throws: LibraryError.notAMovie) { try await add(junk) }
        await #expect(throws: LibraryError.fileMissing) { try await add(library.appending(path: "no.mp4")) }
        let hidden = library.appending(path: ".inprogress")
        try files.createDirectory(at: hidden, withIntermediateDirectories: true)
        let unfinished = try await movie("a.mov", in: hidden)
        await #expect(throws: LibraryError.stillRecording) { try await add(unfinished) }
        #expect(store.recordings.isEmpty)
    }

    @Test func addingWhileRescanningDoesNotDuplicate() async throws {
        let url = try await movie("a.mp4")
        async let rescan = store.rescan()
        async let first: Void = add(url)
        async let second: Void = add(url)
        _ = try await (rescan, first, second)
        #expect(store.recordings.count == 1)
    }

    // MARK: Renaming and deleting

    @Test func renameMovesTheFileAndKeepsTheDate() async throws {
        let item = try await store.add(try await movie("2025-12-18 09.30 – Lesson.mp4"))
        try store.rename(item, to: " Chapter 1/2 ")
        #expect(item.title == "Chapter 1-2")
        #expect(item.url.lastPathComponent == "2025-12-18 09.30 – Chapter 1-2.mp4")
        #expect(exists("2025-12-18 09.30 – Chapter 1-2.mp4"))
        #expect(!exists("2025-12-18 09.30 – Lesson.mp4"))
        #expect(try await store.rescan() == RescanSummary())
    }

    @Test func renameAvoidsOtherFilesButNotItself() async throws {
        let first = try await store.add(try await movie("Algebra.mp4"))
        let second = try await store.add(try await movie("Other.mov", frames: 6))
        let third = try await store.add(try await movie("Third.mp4", frames: 7))
        try store.rename(second, to: "Algebra")
        #expect(second.url.lastPathComponent == "Algebra.mov")
        try store.rename(third, to: "Algebra")
        #expect(third.title == "Algebra (2)")
        try store.rename(third, to: "Algebra")
        #expect(third.title == "Algebra (2)")
        try store.rename(first, to: "algebra")
        #expect(first.title == "algebra")
        #expect(
            try files.contentsOfDirectory(atPath: library.path()).sorted() == [
                "Algebra (2).mp4", "Algebra.mov", "algebra.mp4",
            ]
        )
    }

    @Test func renameOfALostFileFails() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try move("a.mp4", "b.mp4")
        #expect(throws: LibraryError.fileMissing) { try store.rename(item, to: "c") }
        #expect(item.title == "a")
    }

    @Test func deleteMovesToTrash() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        let thumbnail = try await store.thumbnail(for: item)
        try store.delete(item)
        #expect(store.recordings.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: trash.path()) == ["a.mp4"])
        #expect(!files.fileExists(atPath: thumbnail.path()))
        #expect(try await store.rescan() == RescanSummary())
    }

    @Test func failedDeleteKeepsTheRecording() async throws {
        struct NoTrash: Error {}
        let store = try LibraryStore(folder: library, storeURL: nil, thumbnailFolder: root("t")) { _ in throw NoTrash()
        }
        let item = try await store.add(try await movie("a.mp4"))
        #expect(throws: NoTrash.self) { try store.delete(item) }
        #expect(store.recordings.count == 1)
        #expect(exists("a.mp4"))
    }

    // MARK: Rescan

    @Test func adoptsNewMoviesOnly() async throws {
        try await movie("2025-12-18 09.30 – One.mp4")
        try files.createDirectory(at: library.appending(path: "Class 7B"), withIntermediateDirectories: true)
        try await movie("Class 7B/Two.mov", frames: 6)
        try files.createDirectory(at: library.appending(path: ".inprogress"), withIntermediateDirectories: true)
        try await movie(".inprogress/Three.mov", frames: 7)
        try Data("x".utf8).write(to: library.appending(path: "notes.txt"))
        try Data("x".utf8).write(to: library.appending(path: "half copied.mp4"))

        #expect(try await store.rescan() == RescanSummary(added: 2, unreadable: 1))
        #expect(store.items(sortedBy: .title).map(\.title) == ["One", "Two"])
    }

    @Test func followsFinderRenamesAndMoves() async throws {
        let first = try await store.add(try await movie("2025-12-18 09.30 – One.mp4"))
        let second = try await store.add(try await movie("Two.mp4", frames: 6))
        let date = first.date
        try files.createDirectory(at: library.appending(path: "Sub"), withIntermediateDirectories: true)
        try move("2025-12-18 09.30 – One.mp4", "Geometry.mp4")
        try move("Two.mp4", "Sub/Two.mp4")

        #expect(try await store.rescan() == RescanSummary(updated: 2))
        #expect(first.title == "Geometry")
        #expect(first.date == date)
        #expect(second.url.path().hasSuffix("Library/Sub/Two.mp4"))
    }

    @Test func swappedNamesStayWithTheirContent() async throws {
        let first = try await store.add(try await movie("a.mp4", frames: 5))
        let second = try await store.add(try await movie("b.mp4", frames: 30))
        try move("a.mp4", "x.mp4")
        try move("b.mp4", "a.mp4")
        try move("x.mp4", "b.mp4")
        _ = try await store.rescan()
        #expect((first.title, second.title) == ("b", "a"))
        #expect(first.duration < second.duration)
    }

    @Test func deletedFilesAreMarkedAndComeBack() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        // Copied elsewhere and back: a new file number, the same content.
        try files.copyItem(at: item.url, to: root("backup.mp4"))
        try files.removeItem(at: item.url)
        #expect(try await store.rescan() == RescanSummary(missing: 1))
        #expect(item.isMissing)
        #expect(try await store.rescan() == RescanSummary())

        try files.copyItem(at: root("backup.mp4"), to: library.appending(path: "restored.mp4"))
        #expect(try await store.rescan() == RescanSummary(returned: 1))
        #expect(!item.isMissing)
        #expect(item.title == "restored")
        #expect(store.recordings.count == 1)
    }

    @Test func aDuplicateBecomesItsOwnRecording() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try files.copyItem(at: item.url, to: library.appending(path: "a copy.mp4"))
        #expect(try await store.rescan() == RescanSummary(added: 1))
        #expect(item.title == "a")
    }

    @Test func noticesAFileReplacedByAnotherApp() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try files.removeItem(at: item.url)
        try await movie("a.mp4", frames: 60)
        #expect(try await store.rescan() == RescanSummary(updated: 1))
        #expect(abs(item.duration - 2) < 0.05)
        #expect(store.recordings.count == 1)
    }

    @Test func aMissingFolderLosesNothing() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try files.moveItem(at: library, to: root("Away"))
        #expect(try await store.rescan() == RescanSummary(missing: 1))
        try files.moveItem(at: root("Away"), to: library)
        #expect(try await store.rescan() == RescanSummary(returned: 1))
        #expect(!item.isMissing)
    }

    @Test func anUnreadableFolderIsAnErrorNotAnEmptyLibrary() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: library.path())
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path()) }
        await #expect(throws: (any Error).self) { try await store.rescan() }
        #expect(!item.isMissing)
    }

    @Test func changingTheFolderKeepsOldRecordings() async throws {
        let old = try await store.add(try await movie("old.mp4"))
        let other = root("Other")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try await movie("new.mp4", frames: 6, in: other)
        #expect(try await store.changeFolder(to: other) == RescanSummary(added: 1))
        #expect(!old.isMissing)
        #expect(store.recordings.count == 2)
    }

    @Test func renamingDuringARescanIsNotUndone() async throws {
        for index in 1...4 { try await movie("\(index).mp4", frames: index + 4) }
        _ = try await store.rescan()
        let item = try #require(store.items(matching: "1").first)
        async let rescan = store.rescan()
        await Task.yield()
        try store.rename(item, to: "Renamed")
        _ = try await rescan
        #expect(item.title == "Renamed")
        #expect(!item.isMissing)
        #expect(store.recordings.count == 4)
    }

    // MARK: Lists and storage

    @Test func sortsAndSearches() async throws {
        for (index, title) in ["Équations 10", "équations 2", "Biology cells"].enumerated() {
            try await movie("2025-12-1\(index) 09.30 – \(title).mp4", frames: index + 5)
        }
        _ = try await store.rescan()
        #expect(store.items().map(\.title) == ["Biology cells", "équations 2", "Équations 10"])
        #expect(store.items(sortedBy: .oldestFirst).first?.title == "Équations 10")
        #expect(store.items(sortedBy: .title).map(\.title) == ["Biology cells", "équations 2", "Équations 10"])
        #expect(store.items(matching: " EQUATIONS ").count == 2)
        #expect(store.items(matching: "cell bio").count == 1)
        #expect(store.items(matching: "physics").isEmpty)
    }

    @Test func recordsSurviveARelaunch() async throws {
        let database = root("Support/library.store")
        let id: UUID
        do {
            let store = try Self.makeStore(root, storeURL: database)
            id = try await store.add(try await movie("a.mp4")).id
        }
        try move("a.mp4", "b.mp4")
        let store = try Self.makeStore(root, storeURL: database)
        #expect(store.recordings.map(\.id) == [id])
        #expect(try await store.rescan() == RescanSummary(updated: 1))
        #expect(store.recordings.first?.title == "b")
    }

    // MARK: Trimming

    @Test func trimReplacesTheFile() async throws {
        let url = try await TestMovie(tones: TestMovie.micAndSystem).write(to: library.appending(path: "a.mp4"))
        let item = try await store.add(url)
        let oldThumbnail = try await store.thumbnail(for: item)
        let range = CMTimeRange(start: CMTime(value: 1, timescale: 1), end: CMTime(value: 2, timescale: 1))
        let result = try await store.trim(item, keeping: range)
        #expect(result.url.lastPathComponent == "a.mp4")
        #expect(abs(item.duration - 1) < 0.05)
        #expect(try await Inspect.frames(in: item.url).map(\.number) == Array(30..<60))
        #expect(try await store.thumbnail(for: item) != oldThumbnail)
        #expect(try files.contentsOfDirectory(atPath: library.path()) == ["a.mp4"])
        #expect(try await store.rescan() == RescanSummary())
    }

    @Test func cancelledOrOvertakenTrimLeavesTheOriginal() async throws {
        let item = try await store.add(try await movie("a.mp4", frames: 90))
        let before = try Data(contentsOf: item.url)
        let range = CMTimeRange(start: .zero, end: CMTime(value: 1, timescale: 1))
        let cancelled = Task { try await store.trim(item, keeping: range, method: .reencode) }
        cancelled.cancel()
        await #expect(throws: (any Error).self) { try await cancelled.value }
        #expect(try Data(contentsOf: item.url) == before)

        let overtaken = Task { try await store.trim(item, keeping: range, method: .reencode) }
        await Task.yield()
        try store.delete(item)
        await #expect(throws: (any Error).self) { try await overtaken.value }
        #expect(store.recordings.isEmpty)
        #expect(try files.contentsOfDirectory(atPath: library.path()).isEmpty)
    }
}
