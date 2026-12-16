import AVFoundation
import Foundation
import SwiftData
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

    private static func makeStore(
        _ root: TemporaryFolder,
        storeURL: URL?,
        save: @escaping (ModelContext) throws -> Void = { try $0.save() }
    ) throws -> LibraryStore {
        let trash = root("Trash")
        return try LibraryStore(
            folder: root("Library"),
            storeURL: storeURL,
            thumbnailFolder: root("Thumbnails"),
            saveContext: save
        ) {
            try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent))
        }
    }

    private func range(_ start: Double, _ end: Double) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )
    }

    private var presentPaths: [String] { store.recordings.filter { !$0.isMissing }.map(\.filePath) }

    /// A missing "Algebra" and a present recording whose file has taken that name.
    private func missingAndReal() async throws -> (missing: RecordingItem, real: RecordingItem) {
        let missing = try await store.add(try await movie("Algebra.mp4", frames: 60))
        let real = try await store.add(try await movie("Final.mp4", frames: 90))
        try files.removeItem(at: missing.url)
        _ = try await store.rescan()
        try store.rename(real, to: "Algebra")
        #expect(missing.isMissing)
        #expect(missing.filePath == real.filePath)
        return (missing, real)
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

    // MARK: Files that belong to another recording

    @Test func deletingAMissingEntryLeavesTheFileWithItsName() async throws {
        let (missing, real) = try await missingAndReal()
        try store.delete(missing)
        #expect(store.recordings.map(\.id) == [real.id])
        #expect(exists("Algebra.mp4"))
        #expect(try files.contentsOfDirectory(atPath: trash.path()).isEmpty)
    }

    @Test func aMissingEntryCannotTouchTheFileWithItsName() async throws {
        let (missing, real) = try await missingAndReal()
        let before = try Data(contentsOf: real.url)
        #expect(throws: LibraryError.fileMissing) { try store.rename(missing, to: "Other") }
        await #expect(throws: LibraryError.fileMissing) { try await store.trim(missing, keeping: range(0, 0.5)) }
        await #expect(throws: LibraryError.fileMissing) { try await store.thumbnail(for: missing) }
        #expect(try Data(contentsOf: real.url) == before)
        #expect(try files.contentsOfDirectory(atPath: library.path()) == ["Algebra.mp4"])
    }

    @Test func namesSwappedInFinderAreNoticedBeforeARescan() async throws {
        let first = try await store.add(try await movie("a.mp4", frames: 30))
        let second = try await store.add(try await movie("b.mp4", frames: 60))
        try move("a.mp4", "x.mp4")
        try move("b.mp4", "a.mp4")
        try move("x.mp4", "b.mp4")
        for item in [first, second] {
            let before = try Data(contentsOf: item.url)
            #expect(throws: LibraryError.fileMissing) { try store.rename(item, to: "c") }
            #expect(throws: LibraryError.fileMissing) { try store.delete(item) }
            await #expect(throws: LibraryError.fileMissing) { try await store.trim(item, keeping: range(0, 0.5)) }
            #expect(try Data(contentsOf: item.url) == before)
        }
        #expect(store.recordings.count == 2)
        _ = try await store.rescan()
        try store.delete(first)
        #expect(try files.contentsOfDirectory(atPath: trash.path()) == ["b.mp4"])
    }

    @Test func aFileEditedInPlaceNeedsARescanFirst() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        let other = try await movie("b.mp4", frames: 30, in: root.url)
        let handle = try FileHandle(forWritingTo: item.url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(contentsOf: other))
        try handle.close()
        #expect(throws: LibraryError.fileChanged) { try store.delete(item) }
        #expect(try await store.rescan() == RescanSummary(updated: 1))
        try store.delete(item)
        #expect(store.recordings.isEmpty)
    }

    @Test func aRestoredCopyStillCounts() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try files.copyItem(at: item.url, to: root("backup.mp4"))
        try files.removeItem(at: item.url)
        try files.copyItem(at: root("backup.mp4"), to: item.url)
        try store.rename(item, to: "b")
        #expect(exists("b.mp4"))
    }

    @Test func changingTheFolderNeverGivesOneFileToTwoEntries() async throws {
        let (missing, real) = try await missingAndReal()
        #expect(try await store.changeFolder(to: root("Other")) == RescanSummary())
        #expect(missing.isMissing)
        #expect(!real.isMissing)
        #expect(presentPaths == [real.filePath])
    }

    @Test func renamingOrAddingOverALostNameTakesItOver() async throws {
        let lost = try await store.add(try await movie("a.mp4"))
        let other = try await store.add(try await movie("b.mp4", frames: 6))
        try files.removeItem(at: lost.url)
        try store.rename(other, to: "a")
        #expect(lost.isMissing)
        #expect(presentPaths == [other.filePath])

        try files.removeItem(at: other.url)
        let new = try await store.add(try await movie("a.mp4", frames: 7))
        #expect(other.isMissing)
        #expect(presentPaths == [new.filePath])
    }

    @Test func addingAFileRenamedInFinderFindsItsEntry() async throws {
        let item = try await store.add(try await movie("a.mp4"))
        try move("a.mp4", "b.mp4")
        #expect(try await store.add(library.appending(path: "b.mp4")) === item)
        #expect(item.title == "b")
        #expect(store.recordings.count == 1)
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

    @Test func aFileChangedDuringTheTrimIsNotReplaced() async throws {
        let item = try await store.add(try await movie("a.mp4", frames: 90))
        let target = item.url
        let newer = try await movie("newer.mp4", frames: 45, in: root.url)
        let content = try Data(contentsOf: newer)
        await #expect(throws: LibraryError.fileChanged) {
            // The last progress call comes when the trimmed movie is ready but not yet in place.
            try await store.trim(item, keeping: range(0, 1)) { value in
                if value == 1 { _ = try? FileManager.default.replaceItemAt(target, withItemAt: newer) }
            }
        }
        #expect(try Data(contentsOf: target) == content)
    }

    /// As if somebody used Finder in the moment between the last check and the replacement.
    @Test func aFileSwappedInAtTheLastMomentIsPutBack() async throws {
        let item = try await store.add(try await movie("a.mp4", frames: 90))
        let original = try Data(contentsOf: item.url)
        let other = try Data(contentsOf: try await movie("b.mp4", frames: 45))
        let scratch = try ScratchFolder(near: item.url)
        defer { scratch.remove() }
        let trimmed = scratch.file(extension: "mp4")
        try Data("trimmed".utf8).write(to: trimmed)
        let expected = try #require(FileFacts.read(item.url))
        #expect(throws: ScratchFolder.ExchangeError.notExpected) {
            try ScratchFolder.exchange(trimmed, withExpected: expected, at: library.appending(path: "a.mp4")) {
                try move("a.mp4", "x.mp4")
                try move("b.mp4", "a.mp4")
            }
        }
        #expect(try Data(contentsOf: trimmed) == Data("trimmed".utf8))
        #expect(try Data(contentsOf: library.appending(path: "a.mp4")) == other)
        #expect(try Data(contentsOf: library.appending(path: "x.mp4")) == original)
    }

    @Test func trimmingWhileNamesAreSwappedNeverCostsAFile() async throws {
        let names = [library.appending(path: "a.mp4"), library.appending(path: "b.mp4")]
        let source = try await movie("source.mp4", frames: 40, in: root.url)
        let other = try await movie("other.mp4", frames: 50, in: root.url)
        let wanted = try Data(contentsOf: other)
        for url in [source, other] { try files.copyItem(at: url, to: names[url == source ? 0 : 1]) }
        let scratch = try ScratchFolder(near: names[0])
        defer { scratch.remove() }
        let expected = try #require(FileFacts.read(names[0]))
        let swapping = Task.detached {
            while !Task.isCancelled {
                renamex_np(names[0].path, names[1].path, UInt32(RENAME_SWAP))
                usleep(.random(in: 0...200))
            }
        }
        var replaced = false
        // What `exchange` says it could not put back; `trim` returns it to the library.
        var stranded: URL?
        for _ in 0..<300 where !replaced && stranded == nil {
            let new = scratch.file(extension: "mp4")
            try Data("trimmed".utf8).write(to: new)
            do {
                try ScratchFolder.exchange(new, withExpected: expected, at: names[0])
                replaced = true
            } catch ScratchFolder.ExchangeError.stranded {
                stranded = new
            } catch ScratchFolder.ExchangeError.notExpected {
                continue
            }
        }
        swapping.cancel()
        await swapping.value
        let left = try (names + [stranded].compactMap(\.self)).map { try Data(contentsOf: $0) }
        #expect(left.contains(wanted), "the other movie is never lost")
        let expectedContent = replaced ? Data("trimmed".utf8) : try Data(contentsOf: source)
        #expect(left.contains(expectedContent), "stranded: \(stranded != nil)")
    }

    @Test func trimKeepsTagsPermissionsAndTheCreationDate() async throws {
        let url = try await movie("a.mp4", frames: 90)
        let path = url.path(percentEncoded: false)
        let created = Date(timeIntervalSince1970: 1_700_000_000)
        try files.setAttributes([.creationDate: created, .posixPermissions: 0o640], ofItemAtPath: path)
        #expect(setxattr(path, "com.example.note", "hi", 2, 0, 0) == 0)
        let item = try await store.add(url)
        try await store.trim(item, keeping: range(0, 1))
        let attributes = try files.attributesOfItem(atPath: path)
        #expect(attributes[.creationDate] as? Date == created)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
        #expect(try #require(attributes[.modificationDate] as? Date).timeIntervalSinceNow > -600)
        #expect(getxattr(path, "com.example.note", nil, 0, 0, 0) == 2)
    }

    @Test func anIdenticalCopyWithItsOwnEntryIsNotTouched() async throws {
        let original = try await store.add(try await movie("a.mp4", frames: 90))
        try files.copyItem(at: original.url, to: library.appending(path: "b.mp4"))
        let copy = try await store.add(library.appending(path: "b.mp4"))
        try files.removeItem(at: original.url)
        try move("b.mp4", "a.mp4")
        #expect(throws: LibraryError.fileMissing) { try store.delete(original) }
        #expect(throws: LibraryError.fileMissing) { try store.rename(original, to: "c") }
        await #expect(throws: LibraryError.fileMissing) { try await store.trim(original, keeping: range(0, 1)) }
        #expect(exists("a.mp4"))
        _ = try await store.rescan()
        #expect(original.isMissing && !copy.isMissing && copy.title == "a")
    }

    @Test func ofIdenticalCopiesTheOneWithTheOldNameReturns() async throws {
        let item = try await store.add(try await movie("m.mp4"))
        try files.moveItem(at: item.url, to: root("backup.mp4"))
        _ = try await store.rescan()
        try files.createDirectory(at: library.appending(path: "Sub"), withIntermediateDirectories: true)
        for name in ["a.mp4", "Sub/m.mp4"] {
            try files.copyItem(at: root("backup.mp4"), to: library.appending(path: name))
        }
        #expect(try await store.rescan() == RescanSummary(added: 1, returned: 1))
        #expect(item.url.path().hasSuffix("Sub/m.mp4"))
    }

    @Test func aMissingEntryDoesNotTakeATrimmedFile() async throws {
        struct DiskFull: Error {}
        final class Switch { var fails = false }
        let database = root("Support/library.store")
        let saving = Switch()
        let store = try Self.makeStore(root, storeURL: database) {
            if saving.fails { throw DiskFull() }
            try $0.save()
        }
        // The older of the two is listed last, the newer first. Both orders must work.
        for (name, year) in [("a", 2020), ("b", 2030)] {
            let date = try #require(DateComponents(calendar: .current, year: year).date)
            let lost = try await store.add(try await movie("\(name).mp4", frames: 60), date: date)
            try files.removeItem(at: lost.url)
            _ = try await store.rescan()
            let real = try await store.add(try await movie("\(name) 2.mp4", frames: 90), date: .now)
            try store.rename(real, to: name)
            saving.fails = true
            try await store.trim(real, keeping: range(0, 1))
            saving.fails = false
            let relaunched = try Self.makeStore(root, storeURL: database)
            _ = try await relaunched.rescan()
            #expect(relaunched.recordings.first { $0.id == real.id }?.isMissing == false)
            #expect(relaunched.recordings.first { $0.id == lost.id }?.isMissing == true)
            _ = try await store.rescan()
        }
    }

    @Test func aFailedSaveAfterATrimIsCaughtUpLater() async throws {
        struct DiskFull: Error {}
        final class Switch { var fails = false }
        let database = root("Support/library.store")
        let saving = Switch()
        let store = try Self.makeStore(root, storeURL: database) {
            if saving.fails { throw DiskFull() }
            try $0.save()
        }
        let item = try await store.add(try await movie("a.mp4", frames: 90))
        saving.fails = true
        let result = try await store.trim(item, keeping: range(1, 3))
        #expect(abs(result.duration - 2) < 0.05)
        #expect(abs(item.duration - 2) < 0.05)

        // Quitting now: the database still describes the old file.
        let relaunched = try Self.makeStore(root, storeURL: database)
        let stale = try #require(relaunched.recordings.first)
        #expect(abs(stale.duration - 3) < 0.05)
        await #expect(throws: LibraryError.fileMissing) { try await relaunched.trim(stale, keeping: range(1, 3)) }
        #expect(abs(try await Inspect.duration(of: item.url) - 2) < 0.05)
        #expect(try await relaunched.rescan() == RescanSummary(updated: 1))
        #expect(abs(stale.duration - 2) < 0.05)
    }

    @Test func aRescanSavesWhatATrimCouldNot() async throws {
        struct DiskFull: Error {}
        final class Switch { var fails = false }
        let database = root("Support/library.store")
        let saving = Switch()
        let store = try Self.makeStore(root, storeURL: database) {
            if saving.fails { throw DiskFull() }
            try $0.save()
        }
        let item = try await store.add(try await movie("a.mp4", frames: 90))
        saving.fails = true
        try await store.trim(item, keeping: range(1, 3))
        saving.fails = false
        #expect(try await store.rescan() == RescanSummary())
        let relaunched = try Self.makeStore(root, storeURL: database)
        #expect(abs(try #require(relaunched.recordings.first).duration - 2) < 0.05)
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
