import AnnotationKit
import Foundation

/// Saves the whiteboard's pages to a file while the teacher draws, and reads them back at the next launch.
@MainActor
final class WhiteboardStore {
    private let file: URL
    private let delay: Duration
    private var document: WhiteboardDocument?
    /// What is on disk.
    private var savedVersion: Version?
    private var scheduled: Task<Void, Never>?
    private var writing: Task<Void, Never>?

    /// Equal as long as nothing was changed.
    private struct Version: Equatable {
        var background: BoardBackground
        var currentPage: Int
        var pages: [UUID]
        var revisions: [Int]

        @MainActor
        init(_ document: WhiteboardDocument) {
            background = document.background
            currentPage = document.currentPageIndex
            pages = document.pages.map(\.id)
            revisions = document.pages.map(\.revision)
        }
    }

    /// `delay` is the time from a change to the save that includes it.
    init(folder: URL, delay: Duration = .seconds(2)) {
        file = folder.appending(path: "Whiteboard.json")
        self.delay = delay
    }

    /// Reads the saved board, or makes a new one, and saves every change of it from now on.
    func load() -> WhiteboardDocument {
        let document = read()
        self.document = document
        savedVersion = Version(document)
        observeChanges(of: self) { if $0.hasChanges { $0.scheduleSave() } }
        return document
    }

    private var hasChanges: Bool { document.map(Version.init) != savedVersion }

    private func read() -> WhiteboardDocument {
        guard FileManager.default.fileExists(atPath: file.path) else { return WhiteboardDocument() }
        do {
            return try WhiteboardDocument(jsonData: Data(contentsOf: file))
        } catch {
            log.error("The saved whiteboard is not readable; starting a new one")
            // Kept, since it may come from a newer version of the app.
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: file, to: aside)
            return WhiteboardDocument()
        }
    }

    /// Not postponed by further changes, so that steady drawing is saved too.
    private func scheduleSave() {
        guard scheduled == nil else { return }
        scheduled = Task {
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { save() }
        }
    }

    private func save() {
        scheduled?.cancel()
        scheduled = nil
        guard let document, hasChanges else { return }
        let version = Version(document)
        let snapshot = document.snapshot
        writing = Task { [file, previous = writing] in
            await previous?.value
            // After a failure the next change or `finish()` tries again.
            if await Self.write(snapshot, to: file) { savedVersion = version }
        }
    }

    @concurrent
    private nonisolated static func write(_ snapshot: WhiteboardDocument.Snapshot, to file: URL) async -> Bool {
        do {
            let folder = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try snapshot.jsonData().write(to: file, options: .atomic)
            return true
        } catch {
            log.error("Cannot save the whiteboard")
            return false
        }
    }

    /// Saves now, also what could not be saved before, and waits until it is on disk.
    func finish() async {
        await writing?.value
        save()
        await writing?.value
    }
}
