import AppKit
import CoreMedia
import LibraryKit
import Observation
import PlatformKit
import StudioKit

/// Library and review windows, and the list of recordings behind them.
@MainActor
@Observable
final class LibraryCoordinator: FeatureCoordinator {
    /// Something the user should know about the library as a whole.
    enum Problem: Equatable {
        /// The records are kept in memory only, rebuilt from the files.
        case databaseUnavailable
        case folderUnreadable
    }

    /// Nil only if even a library in memory cannot be made; recordings are then reachable through Finder.
    private(set) var store: LibraryStore?
    private(set) var problems: [Problem] = []
    /// False until the first look at the folder is done.
    private(set) var hasScanned = false

    /// The services own this object, but a question or a scan can keep it alive a little longer than them. So it has a
    /// share in what it needs at any time, and reaches the other features only while they exist.
    @ObservationIgnored private(set) weak var services: AppServices?
    @ObservationIgnored let configuration: LaunchConfiguration
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored let questions: OpenQuestions
    @ObservationIgnored let thumbnails = ThumbnailLoader()
    /// A new recording the app put on the clipboard.
    @ObservationIgnored let copiedFile = CopiedFile()
    @ObservationIgnored private(set) var reviews: [UUID: ReviewController] = [:]
    /// Studio windows, by the recording each was opened with.
    @ObservationIgnored private(set) var studios: [UUID: StudioController] = [:]
    /// Clips cut or copied in one studio window can be pasted in another.
    @ObservationIgnored let studioClipboard = StudioClipboard()
    @ObservationIgnored private(set) var libraryWindow: HostedWindow?
    @ObservationIgnored private let folderSetting: @MainActor () -> URL
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherScan = false
    @ObservationIgnored private var isStopped = false

    /// Answers questions in tests.
    @ObservationIgnored var answer: ((Prompt.Question) -> Int)?

    var prompt: Prompt {
        Prompt(
            questions: questions,
            uncoverWindows: { [weak services] in services?.annotation.uncoverWindows() },
            answer: answer
        )
    }

    convenience init(services: AppServices) {
        let (configuration, settings) = (services.configuration, services.settings)
        self.init(services: services) { configuration.libraryFolder ?? settings.libraryFolder }
    }

    /// `folderSetting` must read observable properties: the library follows when they change.
    init(services: AppServices, folderSetting: @escaping @MainActor () -> URL) {
        self.services = services
        configuration = services.configuration
        settings = services.settings
        questions = services.questions
        self.folderSetting = folderSetting
    }

    // MARK: - Life cycle

    func start() {
        openStore()
        followFolderSetting()
    }

    func stop() {
        isStopped = true
        scan?.cancel()
    }

    /// Asks about running exports and trims that were chosen but not made.
    func prepareToQuit() async -> Bool {
        for review in Array(reviews.values) where !(await review.mayClose()) { return false }
        for studio in Array(studios.values) where !(await studio.mayClose()) { return false }
        return true
    }

    private func openStore() {
        let folder = folderSetting()
        let database = configuration.applicationSupportFolder.appending(path: "Library.store")
        do {
            store = try makeStore(folder: folder, database: database)
        } catch {
            log.error("The library database cannot be opened; using memory only")
            problems.append(.databaseUnavailable)
            store = try? makeStore(folder: folder, database: nil)
        }
    }

    private func makeStore(folder: URL, database: URL?) throws -> LibraryStore {
        guard let sandbox = configuration.sandboxFolder else {
            return try LibraryStore(
                folder: folder,
                storeURL: database,
                thumbnailFolder: configuration.thumbnailFolder
            )
        }
        return try LibraryStore(
            folder: folder,
            storeURL: database,
            thumbnailFolder: configuration.thumbnailFolder,
            moveToTrash: { try Self.moveToSandboxTrash($0, sandbox: sandbox) }
        )
    }

    private static func moveToSandboxTrash(_ file: URL, sandbox: URL) throws {
        let trash = sandbox.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString) \(file.lastPathComponent)"
        try FileManager.default.moveItem(at: file, to: trash.appending(path: name))
    }

    // MARK: - Keeping up with the folder

    /// Also does the first scan.
    private func followFolderSetting() {
        observeChanges(of: self) { library in
            _ = library.folderSetting()
        } then: { library in
            library.rescan()
        }
    }

    /// Looks for files that were added, renamed or deleted outside the app, and moves to the folder in the settings if it
    /// is another one or could not be used before. Recordings in the old folder stay. Cheap when nothing changed.
    func rescan() {
        guard scan == nil else {
            needsAnotherScan = true
            return
        }
        scan = Task {
            repeat {
                needsAnotherScan = false
                do {
                    try await update()
                    setProblem(.folderUnreadable, false)
                } catch {
                    setProblem(.folderUnreadable, true)
                }
                hasScanned = true
            } while needsAnotherScan && !isStopped
            scan = nil
        }
    }

    private func update() async throws {
        guard let store else { return }
        let wanted = folderSetting()
        if wanted.standardizedFileURL == store.folder.standardizedFileURL {
            try await store.rescan()
        } else {
            try await store.changeFolder(to: wanted)
        }
    }

    func waitForScan() async { await scan?.value }

    private func setProblem(_ problem: Problem, _ exists: Bool) {
        guard problems.contains(problem) != exists else { return }
        if exists { problems.append(problem) } else { problems.removeAll { $0 == problem } }
    }

    // MARK: - Windows

    func showLibrary() {
        rescan()
        if let libraryWindow { return libraryWindow.show() }
        guard let services else { return }
        let hosted = HostedWindow(
            LibraryView(library: self),
            size: CGSize(width: 900, height: 620),
            minimumSize: CGSize(width: 480, height: 360),
            frameName: "Library",
            services: services
        )
        hosted.window.title = "Library"
        hosted.didBecomeKey = { [weak self] in self?.rescan() }
        hosted.didClose = { [weak self] in self?.libraryWindow = nil }
        libraryWindow = hosted
        hosted.show()
    }

    /// Adds a finished recording to the library and opens it for review. For the recording feature; call it once the
    /// file is complete and in the library folder.
    @discardableResult
    func recordingFinished(at url: URL) -> Task<Void, Never> {
        Task {
            do {
                guard let store else { throw LibraryError.processingFailed }
                review(try await store.add(url).id, isNew: true)
            } catch {
                log.error("A finished recording could not be added to the library")
                let choice = await prompt.ask(
                    "Your recording is saved, but can't be shown here",
                    "\(error.localizedDescription) The file is in your recordings folder.",
                    choices: [.init(title: "Show in Finder"), .init(title: "OK")],
                    on: hostWindow(nil)
                )
                if choice == 0 { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    /// Opens the review window of a recording, or brings it to the front.
    func review(_ id: UUID, isNew: Bool = false) {
        if let open = reviews[id] { return open.hosted.show() }
        guard let services, let model = ReviewModel(id: id, library: self) else { return }
        let review = ReviewController(model: model, library: self, startsWithTitle: isNew)
        reviews[id] = review
        review.hosted.didClose = { [weak self] in
            self?.reviews[id] = nil
            model.close()
            self?.cameraMayComeBack()
        }
        // Not while the next one is starting: its camera would stay off.
        if services.recording.phase == .notRecording { services.camera.stepAside() }
        review.hosted.show()
    }

    /// Opens a studio window that starts with the whole recording on its timeline, or brings it to the front.
    func openStudio(_ id: UUID) {
        if let open = studios[id] { return open.hosted.show() }
        guard let services, let recording = summary(id), !recording.isMissing else { return }
        let clip = StudioClip.movie(url: recording.url, title: recording.title, duration: recording.duration)
        let document = StudioDocument(timeline: StudioTimeline(clips: [clip]), clipboard: studioClipboard)
        let temporary = configuration.sandboxFolder ?? FileManager.default.temporaryDirectory
        let model = StudioModel(
            document: document,
            cacheFolder: temporary.appending(path: "Studio \(UUID().uuidString)", directoryHint: .isDirectory),
            // Test runs stay silent.
            isMuted: configuration.sandboxFolder != nil
        )
        let studio = StudioController(model: model, library: self, title: recording.title)
        studios[id] = studio
        studio.hosted.didClose = { [weak self] in
            self?.studios[id] = nil
            model.close()
            self?.cameraMayComeBack()
        }
        if services.recording.phase == .notRecording { services.camera.stepAside() }
        studio.hosted.show()
    }

    /// The camera stays off while a recording is played in a review or studio window.
    private func cameraMayComeBack() {
        if reviews.isEmpty, studios.isEmpty { services?.camera.comeBack() }
    }

    // MARK: - Actions on recordings

    func summary(_ id: UUID) -> RecordingSummary? { item(id).map(RecordingSummary.init) }

    func item(_ id: UUID) -> RecordingItem? { store?.recordings.first { $0.id == id } }

    /// In the given order. Use this for several at once: looking up each alone is slow in a large library.
    func summaries(_ ids: [UUID]) -> [RecordingSummary] {
        let wanted = Set(ids)
        let found = (store?.recordings ?? []).filter { wanted.contains($0.id) }.map { ($0.id, RecordingSummary($0)) }
        let byID = Dictionary(found, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Files that exist, in the given order.
    func files(_ ids: [UUID]) -> [URL] { summaries(ids).filter { !$0.isMissing }.map(\.url) }

    func revealInFinder(_ ids: [UUID]) {
        let files = files(ids)
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    func openFolder() { NSWorkspace.shared.open(store?.folder ?? folderSetting()) }

    /// Puts the files themselves on the clipboard, ready to paste in Finder, Mail or a chat.
    @discardableResult
    func copyFiles(_ ids: [UUID], to pasteboard: NSPasteboard = .general, on window: NSWindow?) async -> Bool {
        let files = await filesToSend(ids, for: .copying, on: window)
        guard !files.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(files as [NSURL])
    }

    /// The files to hand to another app. Asks about what the receiver would not expect: a trim that was chosen but not
    /// saved, and sound that many players leave out. Empty if the user cancels.
    func filesToSend(_ ids: [UUID], for purpose: FilePurpose, on window: NSWindow?) async -> [URL] {
        for id in ids {
            if let review = reviews[id], !(await review.settle(before: purpose)) { return [] }
        }
        let recordings = summaries(ids).filter { !$0.isMissing }
        let files = recordings.map(\.url)
        let count = await SeparateSound.count(in: files)
        guard count > 0, let first = recordings.first else { return files }

        let isSingle = recordings.count == 1
        let anyway = Prompt.Choice(title: "\(purpose.verb) Anyway")
        let choice = await prompt.ask(
            isSingle
                ? "“\(first.title)” has separate sound from the microphone and the Mac"
                : "\(count) of these recordings have separate sound from the microphone and the Mac",
            "Many players only play the first of the two. "
                + (isSingle
                    ? "An exported copy has both mixed together."
                    : "To mix them, open such a recording and export it."),
            choices: (isSingle ? [.init(title: "Export Mixed Copy…")] : []) + [anyway, .init(title: "Cancel")],
            on: hostWindow(window)
        )
        switch choice - (isSingle ? 1 : 0) {
        case 0: return files
        case -1:
            review(first.id)
            return await reviews[first.id]?.export(.original, isSettled: true).map { [$0] } ?? []
        default: return []
        }
    }

    /// Whether these recordings can be dragged to another app right now. A drag can't wait for an answer, so if one is
    /// needed, for example about a trim that was not saved, this asks and the teacher drags again afterwards.
    func mayDrag(_ ids: [UUID]) -> Bool {
        let unsettled = ids.compactMap { reviews[$0] }.filter { !$0.isSettledForDrag }
        guard !unsettled.isEmpty else { return true }
        Task { for review in unsettled where !(await review.settle(before: .dragging)) { return } }
        return false
    }

    /// Where to ask something: `window`, or the library if there is none.
    private func hostWindow(_ window: NSWindow?) -> NSWindow {
        if let window { return window }
        showLibrary()
        return libraryWindow?.window ?? NSWindow()
    }

    /// Returns false, after telling why, if the recording keeps its old name.
    @discardableResult
    func rename(_ id: UUID, to title: String, on window: NSWindow?) async -> Bool {
        guard let item = item(id), item.title != title, !title.allSatisfy(\.isWhitespace) else { return true }
        do {
            try requireIdle(id)
            let old = RecordingSummary(item).url
            try await afterOutsideChanges { try store?.rename(item, to: title) }
            if let new = summary(id)?.url { copiedFile.moved(from: old, to: new) }
            return true
        } catch {
            await prompt.tell(
                "The recording couldn't be renamed",
                error.localizedDescription,
                on: hostWindow(window)
            )
            return false
        }
    }

    /// Replaces the recording by the given part of it.
    func trim(
        _ id: UUID,
        keeping range: CMTimeRange,
        method: TrimMethod,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard let store, let item = item(id) else { throw LibraryError.fileMissing }
        let before = RecordingSummary(item)
        do {
            try await store.trim(item, keeping: range, method: method, progress: progress)
        } catch let error as LibraryError where Self.isOutsideChange(error) {
            try await store.rescan()
            // Only if it was just renamed or moved. In a different video the chosen times mean something else.
            guard let after = summary(id), !after.isMissing, after.fileSize == before.fileSize,
                after.duration == before.duration
            else { throw error }
            try await store.trim(item, keeping: range, method: method, progress: progress)
        }
    }

    /// Tries again after a rescan if files were renamed or changed in Finder since the last one.
    private func afterOutsideChanges(_ change: () throws -> Void) async throws {
        do {
            try change()
        } catch let error as LibraryError where Self.isOutsideChange(error) {
            try await store?.rescan()
            try change()
        }
    }

    private static func isOutsideChange(_ error: LibraryError) -> Bool {
        error == .fileMissing || error == .fileChanged
    }

    /// Asks first, then moves the files to the Trash and closes their review windows.
    func delete(_ ids: [UUID], on window: NSWindow?) async {
        let recordings = summaries(ids)
        guard let first = recordings.first else { return }
        let what = recordings.count == 1 ? "“\(first.title)”" : "\(recordings.count) recordings"
        let onlyMissing = recordings.allSatisfy(\.isMissing)
        let choice = await prompt.ask(
            onlyMissing ? "Remove \(what) from the library?" : "Move \(what) to the Trash?",
            onlyMissing
                ? "The file can't be found. If it turns up in the recordings folder again, so will the recording."
                : "You can get the \(recordings.count == 1 ? "file" : "files") back from the Trash until you empty it.",
            choices: [
                .init(title: onlyMissing ? "Remove" : "Move to Trash"), .init(title: "Cancel"),
            ],
            on: hostWindow(window)
        )
        guard choice == 0 else { return }
        // Finds files that were renamed meanwhile. Without this only their entries would go, and come back later.
        _ = try? await store?.rescan()
        var failure: (any Error)?
        for recording in recordings {
            do {
                try requireIdle(recording.id)
                if reviews[recording.id]?.isAsking == true { throw Busy() }
                guard let item = item(recording.id) else { continue }
                // It turned up again, and the question was only about the entry.
                if recording.isMissing, !item.isMissing { continue }
                reviews[recording.id]?.model.releaseFile()
                try await afterOutsideChanges { try store?.delete(item) }
                reviews[recording.id]?.hosted.window.close()
            } catch {
                reviews[recording.id]?.model.reload()
                failure = failure ?? error
            }
        }
        if let failure {
            await prompt.tell(
                "Not everything could be moved to the Trash",
                failure.localizedDescription,
                on: hostWindow(window)
            )
        }
    }

    private struct Busy: LocalizedError {
        var errorDescription: String? {
            "It is being trimmed or exported, or its window has an open question. Finish or cancel that first."
        }
    }

    private func requireIdle(_ id: UUID) throws {
        if reviews[id]?.model.activity != nil { throw Busy() }
    }
}
