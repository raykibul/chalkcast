import AppKit
import LibraryKit
import Testing

@testable import AppShell

/// Drives review windows that are never shown, answering their questions from a list.
@MainActor
@Suite struct ReviewTests {
    private final class Script {
        var answers: [String] = []
        var questions: [Prompt.Question] = []
        var titles: [String] { questions.map(\.title) }

        func answer(_ question: Prompt.Question) -> Int {
            questions.append(question)
            let wanted = answers.isEmpty ? "Cancel" : answers.removeFirst()
            return question.choices.firstIndex { $0.title == wanted } ?? question.choices.count - 1
        }
    }

    private let sandbox: Sandbox
    private let services: AppServices
    private let script = Script()
    private var library: LibraryCoordinator { services.library }
    private var folder: URL { sandbox.folder.appending(path: "Library") }
    private var exported: URL { sandbox.folder.appending(path: "Exported.mp4") }

    init() throws {
        sandbox = try Sandbox()
        services = sandbox.makeServices()
        let script = script
        services.library.answer = { script.answer($0) }
    }

    private func review(_ movie: SampleMovie = SampleMovie(seconds: 8, keyframeInterval: 2)) async throws
        -> ReviewController
    {
        try await movie.write(to: folder.appending(path: "Lesson.mp4"))
        library.start()
        await library.waitForScan()
        let id = try #require(library.store?.recordings.first?.id)
        let model = try #require(ReviewModel(id: id, library: library))
        return ReviewController(model: model, library: library, startsWithTitle: true)
    }

    private func close(_ review: ReviewController) {
        review.window.close()
        review.model.close()
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".mp4") }.sorted()
    }

    private func duration(_ url: URL) async throws -> Double { try await SampleMovie.duration(of: url) }

    // MARK: - Title

    @Test func closingSavesATypedTitle() async throws {
        let review = try await review()
        defer { close(review) }
        review.model.titleDraft = "Algebra"
        #expect(!review.hosted.shouldClose())
        // Quitting meanwhile waits for the same.
        #expect(await review.mayClose())
        #expect(try files() == ["Algebra.mp4"])
        #expect(script.questions.isEmpty)
    }

    @Test func quittingSavesATypedTitle() async throws {
        let review = try await review()
        defer { close(review) }
        review.model.titleDraft = "Geometry"
        #expect(await review.mayClose())
        #expect(try files() == ["Geometry.mp4"])
        #expect(script.questions.isEmpty)
    }

    @Test func exportingSavesATypedTitleFirst() async throws {
        let review = try await review()
        defer { close(review) }
        var offered = ""
        review.askForDestination = { recording, _ in
            offered = recording.title
            return exported
        }
        review.model.titleDraft = "Algebra"
        #expect(await review.export(.original) == exported)
        #expect(offered == "Algebra")
        #expect(try files() == ["Algebra.mp4"])
        #expect(script.questions.isEmpty)
    }

    @Test func aRefusedTitleIsReportedOnceAndKeepsTheWindowOpen() async throws {
        let review = try await review()
        defer { close(review) }
        let path = folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        review.model.titleDraft = "Algebra"
        // Return, and then the loss of the focus.
        async let first = review.commitTitle()
        async let second = review.commitTitle()
        #expect(await [first, second].contains(false))
        #expect(script.titles == ["The recording couldn't be renamed"])
        #expect(review.model.titleDraft == nil)

        review.model.titleDraft = "Algebra"
        #expect(await !review.mayClose())
    }

    // MARK: - Trim that was not saved

    @Test(arguments: [("Trim First", 4.0), ("Use Whole Recording", 8.0)])
    func exportAsksAboutAnUnsavedTrim(answer: String, seconds: Double) async throws {
        let review = try await review()
        defer { close(review) }
        review.askForDestination = { _, _ in exported }
        review.model.moveTrimStart(to: 4)
        script.answers = [answer]
        #expect(await review.export(.original) == exported)
        #expect(script.titles == ["Trim the recording before exporting it?"])
        #expect(abs(try await duration(exported) - seconds) < 0.15)
        #expect(abs(try #require(review.model.recording).duration - seconds) < 0.15)
        #expect(review.model.trim.isTrimmed == (seconds == 8))
        #expect(review.model.exported == exported)
    }

    @Test func sharingAndCopyingAskToo() async throws {
        let review = try await review()
        defer { close(review) }
        review.model.moveTrimStart(to: 4)
        #expect(await review.settle(before: .sharing) == false)
        script.answers = ["Use Whole Recording"]
        #expect(await review.settle(before: .copying))
        #expect(
            script.titles == ["Trim the recording before sharing it?", "Trim the recording before copying it?"]
        )
    }

    // MARK: - Dragging

    @Test func draggingAsksAboutAnUnsavedTrimFirst() async throws {
        let model = try #require(try await openedReview())
        let review = try #require(library.reviews[model.id])
        #expect(library.mayDrag([model.id]) && script.questions.isEmpty)

        model.moveTrimStart(to: 4)
        #expect(!library.mayDrag([model.id]))
        #expect(await eventually { self.script.titles == ["Trim the recording before dragging it?"] })
        #expect(script.questions[0].message.hasSuffix("Then drag it again."))
        #expect(await eventually { !review.isAsking })
        #expect(!review.hosted.mayDragDocument(), "cancelled, so the next drag asks again")
        #expect(await eventually { self.script.titles.count == 2 && !review.isAsking })

        // The whole recording is fine, until another part is chosen.
        script.answers = ["Use Whole Recording"]
        #expect(!library.mayDrag([model.id]))
        #expect(await eventually { review.isSettledForDrag })
        #expect(library.mayDrag([model.id]) && review.hosted.mayDragDocument())
        #expect(script.titles.count == 3)
        model.moveTrimStart(to: 6)
        script.answers = ["Trim First"]
        #expect(!library.mayDrag([model.id]))
        #expect(await eventually { !model.trim.isTrimmed && review.isSettledForDrag })
        #expect(abs(try await duration(folder.appending(path: "Lesson.mp4")) - 2) < 0.15)
        review.window.close()
    }

    @Test func draggingSavesATypedTitleFirst() async throws {
        let model = try #require(try await openedReview())
        model.titleDraft = "Algebra"
        #expect(!library.mayDrag([model.id]))
        #expect(await eventually { self.script.titles == ["The new title is saved"] }, "not refused without a word")
        #expect(script.questions.first?.message == "Now drag the recording again.")
        #expect(await eventually { self.library.reviews[model.id]?.isSettledForDrag == true })
        #expect(try files() == ["Algebra.mp4"])
        #expect(library.mayDrag([model.id]))

        // Nothing to save, so nothing to wait for.
        for title in ["Algebra", " "] {
            model.titleDraft = title
            #expect(library.mayDrag([model.id]))
        }
        #expect(script.titles.count == 1)
        library.reviews[model.id]?.window.close()
    }

    @Test func draggingWhileAnExportKeepsTheTitleUnsavedSaysSo() async throws {
        let review = try await review(SampleMovie(seconds: 600, frameRate: 1))
        defer { close(review) }
        review.askForDestination = { _, _ in exported }
        let export = Task { await review.export(.hd720) }
        #expect(await eventually { review.model.activity != nil })
        review.model.titleDraft = "Algebra"
        #expect(!review.isSettledForDrag)
        _ = await review.settle(before: .dragging)
        #expect(script.titles == ["The new title isn't saved yet"])
        #expect(try files() == ["Lesson.mp4"])
        await review.model.stopActivity()
        _ = await export.value
    }

    /// The library's own review window, moved off the screen.
    private func openedReview() async throws -> ReviewModel? {
        try await SampleMovie(seconds: 8, keyframeInterval: 2).write(to: folder.appending(path: "Lesson.mp4"))
        library.start()
        await library.waitForScan()
        let id = try #require(library.store?.recordings.first?.id)
        library.review(id)
        library.reviews[id]?.window.orderOut(nil)
        return library.reviews[id]?.model
    }

    /// Only the review after the last recording takes the bubble away. A recording that is starting needs it.
    @Test func aReviewLeavesTheCameraToTheNextRecording() async throws {
        let camera = services.camera
        try #require(await openedReview() != nil)
        let id = try #require(library.reviews.keys.first)
        func close() async {
            library.reviews[id]?.window.close()
            #expect(await eventually { library.reviews.isEmpty })
        }
        await close()
        camera.turnOn()
        try #require(camera.isOn)
        defer { camera.turnOff() }
        for phase in [RecordingPhase.preparing, .countdown, .recording] {
            #expect(services.state.transitionRecording(to: phase))
            library.review(id)
            #expect(camera.isOn, "\(phase)")
            await close()
        }
        #expect(services.state.transitionRecording(to: .notRecording))
        library.review(id)
        #expect(!camera.isOn)
        await close()
        #expect(camera.isOn)
    }

    // MARK: - Life time

    /// Questions, scans and windows can outlast the services for a moment.
    @Test func workGoesOnAlthoughTheServicesAreGone() async throws {
        let sandbox = try Sandbox()
        try await SampleMovie(seconds: 4).write(to: sandbox.folder.appending(path: "Library/Lesson.mp4"))
        var services: AppServices? = sandbox.makeServices()
        weak let gone = services
        let library = try #require(services?.library)
        let annotation = try #require(services?.annotation)
        let controlBar = try #require(services?.controlBar)
        let quitController = try #require(services?.quitController)
        library.answer = { question in question.choices.count - 1 }
        library.start()
        await library.waitForScan()
        let id = try #require(library.store?.recordings.first?.id)
        let model = try #require(ReviewModel(id: id, library: library))
        let review = ReviewController(model: model, library: library, startsWithTitle: false)

        services = nil
        #expect(gone == nil)
        model.titleDraft = "Algebra"
        #expect(await review.commitTitle())
        #expect(library.summary(id)?.title == "Algebra")
        #expect(await review.filesToShare().count == 1)
        model.moveTrimStart(to: 2)
        #expect(!review.isSettledForDrag)
        library.rescan()
        await library.waitForScan()
        library.showLibrary()
        library.review(id)
        #expect(library.libraryWindow == nil && library.reviews.isEmpty)
        #expect(await library.prepareToQuit())
        review.window.close()
        model.close()
        library.stop()

        annotation.pickWidth(2)
        annotation.pick(.palette(1))
        annotation.uncoverWindows()
        #expect(annotation.mode == .idle)
        #expect(await annotation.prepareToQuit())
        annotation.stop()
        controlBar.start()
        #expect(controlBar.panel == nil)
        controlBar.stop()
        let isReady = await withCheckedContinuation { continuation in
            _ = quitController.shouldTerminate { continuation.resume(returning: $0) }
        }
        #expect(isReady)
    }

    // MARK: - More about unsaved trims

    @Test func stoppingAnExportStillAsksAboutTheTrim() async throws {
        let review = try await review(SampleMovie(seconds: 600, frameRate: 1))
        defer { close(review) }
        review.askForDestination = { _, _ in exported }
        review.model.moveTrimStart(to: 4)
        script.answers = ["Use Whole Recording", "Stop", "Cancel"]
        let export = Task { await review.export(.hd720) }
        #expect(await eventually { review.model.activity != nil })
        #expect(await !review.mayClose())
        #expect(script.titles.suffix(2) == ["Stop the export?", "Trim the recording before closing?"])
        #expect(review.model.trim.start == 4)
        #expect(await export.value == nil)
    }

    @Test func aMissingFileIsNotAskedAbout() async throws {
        let review = try await review()
        defer { close(review) }
        review.model.moveTrimStart(to: 4)
        try FileManager.default.removeItem(at: folder.appending(path: "Lesson.mp4"))
        library.rescan()
        await library.waitForScan()
        #expect(await review.mayClose())
        #expect(script.questions.isEmpty)
    }

    @Test func renamingKeepsTheTrim() async throws {
        let review = try await review()
        defer { close(review) }
        // Before the strip has pictures, and before the plan for the new handle position is made.
        review.model.moveTrimStart(to: 3)
        review.model.titleDraft = "Algebra"
        #expect(await review.commitTitle())
        #expect(await eventually { review.window.title == "Algebra" })
        let plan = await review.model.settledPlan()
        #expect(review.model.trim.start == 3)
        #expect(abs(try #require(plan).keptRange.start.seconds - 2) < 0.01)
        #expect(review.model.planProblem == nil)
    }

    // MARK: - Changes in Finder

    @Test func worksOnAFileThatWasJustRenamedInFinder() async throws {
        let review = try await review()
        defer { close(review) }
        func renameOutside(_ from: String, _ to: String) throws {
            try FileManager.default.moveItem(at: folder.appending(path: from), to: folder.appending(path: to))
        }
        try renameOutside("Lesson.mp4", "A.mp4")
        review.model.titleDraft = "B"
        #expect(await review.commitTitle())
        #expect(try files() == ["B.mp4"])

        review.model.moveTrimStart(to: 4)
        _ = await review.model.settledPlan()
        try renameOutside("B.mp4", "C.mp4")
        #expect(await review.model.applyTrim() == .done)
        #expect(abs(try await duration(folder.appending(path: "C.mp4")) - 4) < 0.15)

        try renameOutside("C.mp4", "D.mp4")
        script.answers = ["Move to Trash"]
        await library.delete([review.model.id], on: review.window)
        #expect(try files().isEmpty)
        #expect(script.titles == ["Move “B” to the Trash?"] || script.titles == ["Move “C” to the Trash?"])
        #expect(library.store?.recordings.isEmpty == true)
    }

    @Test func aReplacedVideoIsNotTrimmed() async throws {
        let review = try await review()
        defer { close(review) }
        review.model.moveTrimStart(to: 4)
        _ = await review.model.settledPlan()
        let file = folder.appending(path: "Lesson.mp4")
        let other = sandbox.folder.appending(path: "Other.mp4")
        try await SampleMovie(title: "Another", seconds: 6).write(to: other)
        try Data(contentsOf: other).write(to: file)
        guard case .failed = await review.model.applyTrim() else {
            Issue.record("trimmed a different video")
            return
        }
        #expect(abs(try await duration(file) - 6) < 0.15)
    }

    // MARK: - Separate sound tracks

    @Test func sharingSeparateSoundOffersAMixedCopy() async throws {
        let review = try await review(SampleMovie(seconds: 2, audioTracks: 2))
        defer { close(review) }
        let file = folder.appending(path: "Lesson.mp4")
        #expect(await SeparateSound.count(in: [file]) == 1)
        let ids = [review.model.id]

        #expect(await library.filesToSend(ids, for: .sharing, on: review.window).isEmpty)
        #expect(script.questions.last?.choices.map(\.title) == ["Export Mixed Copy…", "Share Anyway", "Cancel"])
        script.answers = ["Copy Anyway"]
        let sent = await library.filesToSend(ids, for: .copying, on: review.window)
        #expect(sent.map(\.lastPathComponent) == ["Lesson.mp4"])

        review.askForDestination = { _, _ in exported }
        _ = await review.export(.original)
        #expect(await SeparateSound.count(in: [exported]) == 0)
    }

    @Test func oneSoundTrackIsSharedWithoutAQuestion() async throws {
        let review = try await review(SampleMovie(seconds: 2, audioTracks: 1))
        defer { close(review) }
        #expect(await review.filesToShare().count == 1)
        #expect(script.questions.isEmpty)
    }
}
