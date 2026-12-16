import AVFoundation
import Foundation
import LibraryKit
import Testing

@testable import AppShell

@MainActor
@Suite struct LibraryTests {
    private let sandbox: Sandbox
    private let services: AppServices
    private var library: LibraryCoordinator { services.library }
    private var folder: URL { sandbox.folder.appending(path: "Library") }

    init() throws {
        sandbox = try Sandbox()
        services = sandbox.makeServices()
    }

    private func add(_ name: String, _ movie: SampleMovie = SampleMovie(seconds: 1)) async throws -> URL {
        let url = folder.appending(path: "\(name).mp4")
        try await movie.write(to: url)
        return url
    }

    private func titles(_ library: LibraryCoordinator) -> Set<String> {
        Set(library.store?.recordings.map(\.title) ?? [])
    }

    @Test func launchFindsRecordingsOnDisk() async throws {
        _ = try await add("2026-12-14 09.30 – Fractions")
        library.start()
        await library.waitForScan()
        #expect(titles(library) == ["Fractions"])
        #expect(library.problems.isEmpty)
    }

    @Test func aDamagedDatabaseStillShowsEveryRecording() async throws {
        _ = try await add("2026-12-14 09.30 – Fractions")
        let support = sandbox.configuration.applicationSupportFolder
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let database = support.appending(path: "Library.store")
        let damaged = Data("this is not a database".utf8)
        try damaged.write(to: database)

        library.start()
        await library.waitForScan()

        #expect(library.problems == [.databaseUnavailable])
        #expect(titles(library) == ["Fractions"])
    }

    @Test func changingTheFolderSettingTakesEffectLive() async throws {
        _ = try await add("First")
        let other = sandbox.folder.appending(path: "Other")
        try await SampleMovie(seconds: 1).write(to: other.appending(path: "Second.mp4"))
        services.settings.libraryFolder = folder
        let settings = services.settings
        let library = LibraryCoordinator(services: services) { settings.libraryFolder }
        library.start()
        await library.waitForScan()
        #expect(titles(library) == ["First"])

        settings.libraryFolder = other
        #expect(await eventually { titles(library) == ["First", "Second"] })
    }

    @Test func looksUpManyRecordingsInTheGivenOrder() async throws {
        let first = try await add("000")
        for index in 1..<300 {
            try FileManager.default.copyItem(at: first, to: folder.appending(path: String(format: "%03d.mp4", index)))
        }
        library.start()
        await library.waitForScan()
        let recordings = (library.store?.recordings ?? []).shuffled()
        #expect(recordings.count == 300)
        let ids = recordings.map(\.id)
        #expect(library.files([UUID()] + ids).map(\.lastPathComponent) == recordings.map(\.url.lastPathComponent))
    }

    @Test func aFolderThatCannotBeUsedIsTriedAgain() async throws {
        _ = try await add("First")
        let blocked = sandbox.folder.appending(path: "Blocked")
        try Data().write(to: blocked)
        services.settings.libraryFolder = folder
        let settings = services.settings
        let library = LibraryCoordinator(services: services) { settings.libraryFolder }
        library.start()
        await library.waitForScan()

        settings.libraryFolder = blocked
        #expect(await eventually { library.problems == [.folderUnreadable] })
        library.rescan()
        await library.waitForScan()
        #expect(library.problems == [.folderUnreadable])

        try FileManager.default.removeItem(at: blocked)
        try await SampleMovie(seconds: 1).write(to: blocked.appending(path: "Second.mp4"))
        library.rescan()
        await library.waitForScan()
        #expect(library.problems.isEmpty)
        #expect(titles(library) == ["First", "Second"])
    }

    @Test func anUnreadableFolderIsReportedAndRecovers() async throws {
        _ = try await add("Fractions")
        library.start()
        await library.waitForScan()
        let path = folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        library.rescan()
        await library.waitForScan()
        #expect(library.problems == [.folderUnreadable])
        #expect(titles(library) == ["Fractions"])

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        library.rescan()
        await library.waitForScan()
        #expect(library.problems.isEmpty)
    }

    @Test func copiesOnlyFilesThatExist() async throws {
        _ = try await add("Here")
        let gone = try await add("Gone")
        library.start()
        await library.waitForScan()
        try FileManager.default.removeItem(at: gone)
        library.rescan()
        await library.waitForScan()
        let ids = try #require(library.store?.recordings.map(\.id))
        #expect(ids.count == 2)
        #expect(library.files(ids).map(\.lastPathComponent) == ["Here.mp4"])
    }

    // MARK: - Review

    private func makeModel(_ movie: SampleMovie) async throws -> ReviewModel {
        _ = try await add("Lesson", movie)
        library.start()
        await library.waitForScan()
        let id = try #require(library.store?.recordings.first?.id)
        return try #require(ReviewModel(id: id, library: library))
    }

    @Test func quickTrimKeepsFromTheKeyframeBefore() async throws {
        let model = try await makeModel(SampleMovie(seconds: 8, keyframeInterval: 2))
        defer { model.close() }
        model.moveTrimStart(to: 3)
        model.moveTrimEnd(to: 6)
        let plan = try #require(await model.settledPlan())
        #expect(abs(plan.keptRange.start.seconds - 2) < 0.01)
        #expect(abs(plan.extraAtStart - 1) < 0.01)

        #expect(await model.applyTrim() == .done)
        #expect(abs(try #require(model.recording).duration - 4) < 0.15)
        #expect(!model.trim.isTrimmed)
        #expect(abs(model.trim.duration - 4) < 0.15)
    }

    @Test func exactTrimKeepsWhatWasChosen() async throws {
        let model = try await makeModel(SampleMovie(seconds: 8, keyframeInterval: 2))
        defer { model.close() }
        model.moveTrimStart(to: 3)
        model.setExact(true)
        #expect(await model.settledPlan()?.extraAtStart == 0)
        #expect(await model.applyTrim() == .done)
        #expect(abs(try #require(model.recording).duration - 5) < 0.15)
    }

    @Test func aFailedTrimLeavesTheRecordingAndTheChoice() async throws {
        let model = try await makeModel(SampleMovie(seconds: 4))
        defer { model.close() }
        let url = try #require(model.recording?.url)
        model.moveTrimStart(to: 2)
        try Data("damaged".utf8).write(to: url)
        guard case .failed = await model.applyTrim() else { return #expect(Bool(false), "should fail") }
        #expect(model.trim.start == 2)
        #expect(model.activity == nil)
        #expect(try Data(contentsOf: url) == Data("damaged".utf8))
    }

    @Test func aCancelledExportLeavesNoFile() async throws {
        let model = try await makeModel(SampleMovie(seconds: 300, frameRate: 1))
        defer { model.close() }
        let target = sandbox.folder.appending(path: "Export.mp4")
        let export = Task { await model.export(.hd720, to: target) }
        #expect(await eventually { model.activity != nil })
        #expect(!model.canEdit)
        await model.stopActivity()
        #expect(await export.value == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(model.exported == nil)
        #expect(model.canEdit)
    }
}

@Suite struct TrimSelectionTests {
    @Test func handlesStayInOrderAndInside() {
        var trim = TrimSelection(duration: 10)
        #expect(!trim.isTrimmed)
        trim.moveStart(to: -5)
        #expect(trim.start == 0)
        trim.moveEnd(to: 4)
        trim.moveStart(to: 9)
        #expect(trim.start == 3)
        trim.moveEnd(to: 0)
        #expect(trim.end == 4)
        trim.moveEnd(to: 50)
        #expect(trim.end == 10)
        trim.moveStart(to: 0.01)
        #expect(!trim.isTrimmed)
    }

    @Test func aRecordingShorterThanASecondCannotBeTrimmed() {
        var trim = TrimSelection(duration: 0.5)
        trim.moveStart(to: 0.3)
        trim.moveEnd(to: 0.2)
        #expect(!trim.isTrimmed)
    }

    @Test func anUntouchedEndKeepsTheLastPicture() {
        var trim = TrimSelection(duration: 10)
        trim.moveStart(to: 2)
        #expect(trim.timeRange.start.seconds == 2)
        #expect(trim.timeRange.end.seconds > 10)
    }

    @Test func positionsAndTimesMatch() {
        let geometry = TimelineGeometry(width: 528, duration: 100)
        #expect(geometry.x(of: 0) == 14)
        #expect(geometry.x(of: 100) == 514)
        #expect(geometry.time(at: geometry.x(of: 37)) == 37)
        #expect(geometry.time(at: -50) == 0)
        #expect(geometry.time(at: 900) == 100)
    }

    @Test func explainsWhatAQuickCutKeeps() {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        func describe(start: Double) -> TrimDescription {
            TrimDescription(
                TrimPlan(
                    method: .passthrough,
                    requestedRange: CMTimeRange(start: time(10), end: time(42)),
                    keptRange: CMTimeRange(start: time(start), end: time(42))
                )
            )
        }
        #expect(describe(start: 8).kept.contains("0:08.0 – 0:42.0"))
        #expect(describe(start: 8).extra?.contains("0:10.0") == true)
        #expect(describe(start: 10).extra == nil)
    }

    @Test(arguments: [
        (0.0, "0:00", "0:00.0"), (59.96, "0:59", "0:59.9"), (0.3, "0:00", "0:00.3"), (3_723.5, "1:02:03", "1:02:03.5"),
        (-1, "0:00", "0:00.0"),
    ])
    func clock(seconds: Double, plain: String, tenths: String) {
        #expect(TimeText.clock(seconds) == plain)
        #expect(TimeText.clock(seconds, tenths: true) == tenths)
    }
}
