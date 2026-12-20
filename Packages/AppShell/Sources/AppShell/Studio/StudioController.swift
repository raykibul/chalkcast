import AVFoundation
import AppKit
import ImageIO
import LibraryKit
import StudioKit
import UniformTypeIdentifiers

/// A studio window: an editor for putting recordings, other videos and pictures together into a new video.
@MainActor
final class StudioController {
    let model: StudioModel
    private(set) var hosted: HostedWindow!
    /// Shared, because a question can outlast the library. Its window going away ends the cycle.
    private let library: LibraryCoordinator
    /// The title the edited video is saved under, with "(Edited)" added.
    private let baseTitle: String
    private var isPreparingQuestion = false
    private var closing: Task<Bool, Never>?
    /// Shows an open panel. Replaceable for tests, which cannot operate one.
    var chooseMedia: () async -> [URL] = { [] }

    var window: NSWindow { hosted.window }
    /// A question is open, or about to be.
    var isAsking: Bool { isPreparingQuestion || window.attachedSheet != nil }

    init(model: StudioModel, library: LibraryCoordinator, title: String) {
        self.model = model
        self.library = library
        baseTitle = title
        hosted = HostedWindow(
            StudioView(studio: self, model: model),
            size: CGSize(width: 1000, height: 760),
            minimumSize: CGSize(width: 700, height: 560),
            frameName: "Studio",
            services: library.services
        )
        hosted.window.title = "Studio – \(title)"
        hosted.shouldClose = { [weak self] in self?.closeOrAsk() ?? true }
        chooseMedia = { [weak self] in await self?.showOpenPanel() ?? [] }
    }

    // MARK: - Adding videos and pictures

    /// Asks for videos and pictures, and puts them in at the playhead.
    func addMedia() async {
        guard !isAsking, !model.isSaving else { return }
        isPreparingQuestion = true
        let files = await chooseMedia()
        isPreparingQuestion = false
        await add(files)
    }

    /// Puts videos and pictures in at the playhead, in the given order. Tells about files that can't be used.
    func add(_ files: [URL]) async {
        guard !files.isEmpty, !model.isSaving else { return }
        var clips: [StudioClip] = []
        var refused: [String] = []
        for file in files {
            if let clip = await Self.clip(for: file) {
                clips.append(clip)
            } else {
                refused.append(file.lastPathComponent)
            }
        }
        model.edit { $0.insert(clips) }
        guard !refused.isEmpty else { return }
        await library.prompt.tell(
            refused.count == 1 ? "“\(refused[0])” can't be added" : "\(refused.count) files can't be added",
            "Only videos and pictures that macOS can open can go on the timeline.",
            on: window
        )
    }

    /// A clip for a video or picture file. Nil if it is neither, or can't be read.
    static func clip(for file: URL) async -> StudioClip? {
        let type =
            (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: file.pathExtension)
        guard let type else { return nil }
        let title = RecordingFileName.title(of: file.lastPathComponent)
        if type.conforms(to: .image) {
            guard StillImage.canRead(file) else { return nil }
            return .image(url: file, title: title)
        }
        guard type.conforms(to: .audiovisualContent), let duration = await movieDuration(of: file) else { return nil }
        return .movie(url: file, title: title, duration: duration)
    }

    /// The length of a movie with a picture, or nil.
    private nonisolated static func movieDuration(of file: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let facts = try? await asset.load(.duration, .isPlayable), facts.1, facts.0.isNumeric,
            facts.0 > .zero, (try? await asset.loadTracks(withMediaType: .video).first) != nil
        else { return nil }
        return facts.0.seconds
    }

    private func showOpenPanel() async -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .image]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose videos or pictures to add at the playhead"
        if let folder = library.store?.folder { panel.directoryURL = folder }
        library.questions.begin(on: window)
        defer { library.questions.end(on: window) }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }

    // MARK: - Saving

    /// Saves the edit as a new recording in the library, and opens it for review. Returns whether it was saved.
    @discardableResult
    func saveToLibrary() async -> Bool {
        guard !isAsking, !model.isSaving, !model.document.timeline.isEmpty else { return false }
        guard let folder = library.store?.folder else {
            await library.prompt.tell("The edit can't be saved", "The recordings folder can't be used.", on: window)
            return false
        }
        let destination = RecordingFileName.availableURL(in: folder, title: "\(baseTitle) (Edited)", date: .now)
        switch await model.save(to: destination) {
        case .done(let file):
            library.recordingFinished(at: file)
            return true
        case .cancelled:
            return false
        case .failed(let reason):
            await library.prompt.tell("The edited video couldn't be saved", reason, on: window)
            return false
        }
    }

    // MARK: - Closing

    private func closeOrAsk() -> Bool {
        if closing != nil {
            library.questions.bringForward()
            return false
        }
        guard model.isSaving || model.document.hasUnsavedChanges else { return true }
        Task { if await mayClose() { window.close() } }
        return false
    }

    /// Asks about a save in progress and edits that were not saved. Also used before quitting.
    func mayClose() async -> Bool {
        if let closing {
            library.questions.bringForward()
            return await closing.value
        }
        let task = Task { await prepareToClose() }
        closing = task
        defer { closing = nil }
        return await task.value
    }

    private func prepareToClose() async -> Bool {
        guard !isAsking else {
            library.questions.bringForward()
            return false
        }
        isPreparingQuestion = true
        defer { isPreparingQuestion = false }
        if model.isSaving {
            let choice = await library.prompt.ask(
                "Stop saving the edited video?",
                "The new video isn't finished yet. Your recordings are not affected.",
                choices: [.init(title: "Continue"), .init(title: "Stop", isDestructive: true)],
                on: window
            )
            guard choice == 1 else { return false }
            await model.stopSaving()
        }
        guard model.document.hasUnsavedChanges else { return true }
        let choice = await library.prompt.ask(
            "Save the edited video before closing?",
            "Your edits are lost if you don't save them. The recordings you used stay as they are.",
            choices: [.init(title: "Save"), .init(title: "Cancel"), .init(title: "Don't Save", isDestructive: true)],
            on: window
        )
        switch choice {
        case 0:
            isPreparingQuestion = false
            return await saveToLibrary()
        case 2: return true
        default: return false
        }
    }
}

/// Whether ImageIO can read a picture, without decoding it.
enum StillImage {
    static func canRead(_ file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }
}
