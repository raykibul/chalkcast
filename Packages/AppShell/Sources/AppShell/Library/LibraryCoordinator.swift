import AppKit
import LibraryKit
import Observation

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

    @ObservationIgnored unowned let services: AppServices
    @ObservationIgnored let thumbnails = ThumbnailLoader()
    @ObservationIgnored private(set) var reviews: [UUID: ReviewController] = [:]
    @ObservationIgnored private(set) var libraryWindow: HostedWindow?
    @ObservationIgnored private let folderSetting: @MainActor () -> URL
    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherScan = false
    @ObservationIgnored private var isStopped = false

    var prompt: Prompt { Prompt(exclusions: services.captureExclusions) }

    convenience init(services: AppServices) {
        let (configuration, settings) = (services.configuration, services.settings)
        self.init(services: services) { configuration.libraryFolder ?? settings.libraryFolder }
    }

    /// `folderSetting` must read observable properties: the library follows when they change.
    init(services: AppServices, folderSetting: @escaping @MainActor () -> URL) {
        self.services = services
        self.folderSetting = folderSetting
    }

    // MARK: - Life cycle

    func start() {
        openStore()
        followFolderSetting()
        rescan()
    }

    func stop() {
        isStopped = true
        scan?.cancel()
    }

    /// Asks about running exports and trims that were chosen but not made.
    func prepareToQuit() async -> Bool {
        for review in Array(reviews.values) where !(await review.mayClose()) { return false }
        return true
    }

    private func openStore() {
        let configuration = services.configuration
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
        let configuration = services.configuration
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

    private func followFolderSetting() {
        withObservationTracking {
            _ = folderSetting()
        } onChange: { [weak self] in
            // Called before the new value is in place.
            Task { @MainActor in
                guard let self, !self.isStopped else { return }
                self.followFolderSetting()
                await self.useFolder(self.folderSetting())
            }
        }
    }

    /// Recordings in the old folder stay in the list.
    func useFolder(_ folder: URL) async {
        guard let store, folder.standardizedFileURL != store.folder.standardizedFileURL else { return }
        do {
            try await store.changeFolder(to: folder)
            setProblem(.folderUnreadable, false)
        } catch {
            setProblem(.folderUnreadable, true)
        }
    }

    /// Looks for files that were added, renamed or deleted outside the app. Cheap when nothing changed.
    func rescan() {
        guard scan == nil else {
            needsAnotherScan = true
            return
        }
        scan = Task {
            repeat {
                needsAnotherScan = false
                do {
                    try await store?.rescan()
                    setProblem(.folderUnreadable, false)
                } catch {
                    setProblem(.folderUnreadable, true)
                }
                hasScanned = true
            } while needsAnotherScan && !isStopped
            scan = nil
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
                    on: libraryWindow?.window
                )
                if choice == 0 { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
    }

    /// Opens the review window of a recording, or brings it to the front.
    func review(_ id: UUID, isNew: Bool = false) {
        if let open = reviews[id] { return open.hosted.show() }
        guard let model = ReviewModel(id: id, library: self) else { return }
        let review = ReviewController(model: model, library: self, startsWithTitle: isNew)
        reviews[id] = review
        review.hosted.didClose = { [weak self] in
            self?.reviews[id] = nil
            model.close()
        }
        review.hosted.show()
    }

    // MARK: - Actions on recordings

    func summary(_ id: UUID) -> RecordingSummary? { item(id).map(RecordingSummary.init) }

    func item(_ id: UUID) -> RecordingItem? { store?.recordings.first { $0.id == id } }

    /// Files that exist, in the given order.
    func files(_ ids: [UUID]) -> [URL] {
        ids.compactMap { summary($0) }.filter { !$0.isMissing }.map(\.url)
    }

    func revealInFinder(_ ids: [UUID]) {
        let files = files(ids)
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    func openFolder() { NSWorkspace.shared.open(store?.folder ?? folderSetting()) }

    /// Puts the files themselves on the clipboard, ready to paste in Finder, Mail or a chat.
    @discardableResult
    func copyFiles(_ ids: [UUID], to pasteboard: NSPasteboard = .general) -> Bool {
        let files = files(ids)
        guard !files.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(files as [NSURL])
    }

    func rename(_ id: UUID, to title: String, on window: NSWindow?) async {
        guard let item = item(id), item.title != title, !title.allSatisfy(\.isWhitespace) else { return }
        do {
            try requireIdle(id)
            try store?.rename(item, to: title)
        } catch {
            await prompt.tell("The recording couldn't be renamed", error, on: window)
        }
    }

    /// Asks first, then moves the files to the Trash and closes their review windows.
    func delete(_ ids: [UUID], on window: NSWindow?) async {
        let recordings = ids.compactMap { summary($0) }
        guard let first = recordings.first else { return }
        let what = recordings.count == 1 ? "“\(first.title)”" : "\(recordings.count) recordings"
        let onlyMissing = recordings.allSatisfy(\.isMissing)
        let choice = await prompt.ask(
            onlyMissing ? "Remove \(what) from the library?" : "Move \(what) to the Trash?",
            onlyMissing
                ? "The file can't be found. If it turns up in the recordings folder again, so will the recording."
                : "You can get the \(recordings.count == 1 ? "file" : "files") back from the Trash until you empty it.",
            choices: [
                .init(title: onlyMissing ? "Remove" : "Move to Trash", isDestructive: true), .init(title: "Cancel"),
            ],
            on: window
        )
        guard choice == 0 else { return }
        var failure: (any Error)?
        for recording in recordings {
            do {
                try requireIdle(recording.id)
                guard let item = item(recording.id) else { continue }
                reviews[recording.id]?.model.releaseFile()
                try store?.delete(item)
                reviews[recording.id]?.hosted.window.close()
            } catch {
                reviews[recording.id]?.model.reload()
                failure = failure ?? error
            }
        }
        if let failure {
            await prompt.tell("Not everything could be moved to the Trash", failure, on: window)
        }
    }

    private struct Busy: LocalizedError {
        var errorDescription: String? { "It is being trimmed or exported. Wait until that is done, or cancel it." }
    }

    private func requireIdle(_ id: UUID) throws {
        if reviews[id]?.model.activity != nil { throw Busy() }
    }
}
