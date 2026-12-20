import AppKit
import LibraryKit
import UniformTypeIdentifiers

/// A review window: the questions and panels around a `ReviewModel`.
@MainActor
final class ReviewController {
    let model: ReviewModel
    private(set) var hosted: HostedWindow!
    /// Shared, because a question can outlast the library. Its window going away ends the cycle.
    private let library: LibraryCoordinator
    private var isPreparingQuestion = false
    /// The trim for which the teacher chose to drag the whole recording anyway.
    private var trimLeftOutOfDrags: TrimSelection?
    private var committing: Task<Bool, Never>?
    private var closing: Task<Bool, Never>?
    /// Shows a save panel. Replaceable for tests, which cannot operate one.
    var askForDestination: (RecordingSummary, ExportPreset) async -> URL? = { _, _ in nil }
    /// A new recording starts with its title selected, ready to be named. Otherwise Space plays right away.
    let startsWithTitle: Bool

    var window: NSWindow { hosted.window }
    /// A question is open, or about to be.
    var isAsking: Bool { isPreparingQuestion || window.attachedSheet != nil }

    init(model: ReviewModel, library: LibraryCoordinator, startsWithTitle: Bool) {
        self.startsWithTitle = startsWithTitle
        self.model = model
        self.library = library
        hosted = HostedWindow(
            ReviewView(review: self, model: model),
            size: CGSize(width: 860, height: 700),
            minimumSize: CGSize(width: 620, height: 460),
            frameName: "Review",
            services: library.services
        )
        hosted.didBecomeKey = { [weak library] in library?.rescan() }
        hosted.mayDragDocument = { [weak self, weak library] in
            guard let self, let library else { return false }
            return library.mayDrag([self.model.id])
        }
        hosted.shouldClose = { [weak self] in self?.closeOrAsk() ?? true }
        askForDestination = { [weak self] in await self?.showSavePanel($0, $1) }
        followRecording()
    }

    /// Title and file of the window follow the recording.
    private func followRecording() {
        observeChanges(of: self) { review in
            guard let recording = review.model.recording else { return }
            review.window.title = recording.title
            review.window.representedURL = recording.isMissing ? nil : recording.url
        } then: { review in
            if review.model.recording != nil { review.model.reload() }
        }
    }

    // MARK: - Title

    /// Renames the recording to what was typed, if anything. Closing and every action that uses the file start with
    /// this, since a click on a button does not end typing. Returns false if the name was refused.
    @discardableResult
    func commitTitle() async -> Bool {
        finishComposing()
        // Return and then losing the focus both end typing; the second waits for the first.
        if let committing { return await committing.value }
        guard let title = model.titleDraft, model.activity == nil else { return true }
        let task = Task {
            let isRenamed = await library.rename(model.id, to: title, on: window)
            // Shows the name as saved, also when it was adjusted or refused.
            model.titleDraft = nil
            return isRenamed
        }
        committing = task
        defer { committing = nil }
        return await task.value
    }

    /// Takes over a letter that an input method is still putting together.
    private func finishComposing() {
        if let editor = window.firstResponder as? NSTextView, editor.hasMarkedText() { editor.unmarkText() }
    }

    // MARK: - Actions

    func delete() async { await library.delete([model.id], on: window) }

    /// Opens the recording in a studio window, once the title and a chosen trim are settled.
    func openStudio() async {
        guard await settle(before: .editing) else { return }
        library.openStudio(model.id)
    }
    func openFolder() { library.openFolder() }

    func revealInFinder() async {
        if await commitTitle() { library.revealInFinder([model.id]) }
    }

    func copyFile(to pasteboard: NSPasteboard = .general) async {
        await library.copyFiles([model.id], to: pasteboard, on: window)
    }

    func filesToShare() async -> [URL] { await library.filesToSend([model.id], for: .sharing, on: window) }

    /// Makes sure that the file is what the window shows: saves the title, and asks about a trim that was not saved.
    /// Returns false if the user cancels.
    func settle(before purpose: FilePurpose) async -> Bool {
        guard !isAsking else {
            library.questions.bringForward()
            return false
        }
        let hadUnsavedTitle = hasUnsavedTitle
        guard await commitTitle() else { return false }
        guard model.trim.isTrimmed, model.recording?.isMissing == false else {
            if purpose == .dragging, hadUnsavedTitle { await explainTitleToDrag() }
            return true
        }
        isPreparingQuestion = true
        let plan = model.canEdit ? await model.settledPlan() : nil
        let trim = plan.map { _ in Prompt.Choice(title: "Trim First", isDestructive: true) }
        let choices = [trim, .init(title: "Use Whole Recording"), .init(title: "Cancel")].compactMap { $0 }
        let choice = await library.prompt.ask(
            "Trim the recording before \(purpose.gerund) it?",
            [
                "Your trim isn't saved yet.",
                plan.map { "Trim First: \(Self.explanation($0))" } ?? "It can't be saved right now.",
                purpose.nextStep,
            ].compactMap { $0 }.joined(separator: " "),
            choices: choices,
            on: window
        )
        isPreparingQuestion = false
        switch choices[choice].title {
        case "Trim First": return await applyTrim()
        case "Cancel": return false
        default:
            if purpose == .dragging { trimLeftOutOfDrags = model.trim }
            return true
        }
    }

    /// Whether saving the title would change the name of the file. As in `LibraryCoordinator.rename`.
    private var hasUnsavedTitle: Bool {
        guard let title = model.titleDraft else { return false }
        return title != model.recording?.title && !title.allSatisfy(\.isWhitespace)
    }

    /// The drag was refused, since the file had another name when it began.
    private func explainTitleToDrag() async {
        if hasUnsavedTitle {
            await library.prompt.tell(
                "The new title isn't saved yet",
                "It can be saved when the export or trim is finished. Then drag the recording again.",
                on: window
            )
        } else {
            await library.prompt.tell("The new title is saved", "Now drag the recording again.", on: window)
        }
    }

    /// Whether the file can be dragged as it is. If not, `settle(before: .dragging)` has something to do first.
    var isSettledForDrag: Bool {
        guard !isAsking, !hasUnsavedTitle, model.activity?.kind != .trimming else { return false }
        return !model.trim.isTrimmed || model.recording?.isMissing != false || model.trim == trimLeftOutOfDrags
    }

    /// Says what will be kept and asks, since the rest is lost. Returns whether the recording was trimmed.
    @discardableResult
    func saveTrim() async -> Bool {
        guard await commitTitle(), model.canEdit, !isAsking else { return false }
        isPreparingQuestion = true
        guard let plan = await model.settledPlan() else {
            isPreparingQuestion = false
            return false
        }
        let choice = await library.prompt.ask(
            "Trim this recording?",
            Self.explanation(plan),
            choices: [.init(title: "Trim", isDestructive: true), .init(title: "Cancel")],
            on: window
        )
        isPreparingQuestion = false
        return choice == 0 ? await applyTrim() : false
    }

    private static func explanation(_ plan: TrimPlan) -> String {
        let description = TrimDescription(plan)
        return [description.kept + ".", description.extra, "The rest is removed for good. This can't be undone."]
            .compactMap { $0 }.joined(separator: " ")
    }

    private func applyTrim() async -> Bool {
        let outcome = await model.applyTrim()
        if case .failed(let reason) = outcome {
            await library.prompt.tell("The recording couldn't be trimmed", reason, on: window)
        }
        return outcome == .done
    }

    /// Asks where to save, then exports. Returns the new file. `isSettled`: `settle(before:)` has just been called.
    func export(_ preset: ExportPreset, isSettled: Bool = false) async -> URL? {
        if !isSettled { guard await settle(before: .exporting) else { return nil } }
        guard model.canEdit, let recording = model.recording else { return nil }
        isPreparingQuestion = true
        let destination = await askForDestination(recording, preset)
        isPreparingQuestion = false
        guard let destination else { return nil }
        return await export(preset, to: destination)
    }

    private func export(_ preset: ExportPreset, to destination: URL) async -> URL? {
        let outcome = await model.export(preset, to: destination)
        if case .failed(let reason) = outcome {
            await library.prompt.tell("The recording couldn't be exported", reason, on: window)
        }
        return outcome == .done ? destination : nil
    }

    private func showSavePanel(_ recording: RecordingSummary, _ preset: ExportPreset) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = Exporter.suggestedFileName(for: recording.url, preset: preset)
        panel.prompt = "Export"
        panel.message = "Export a copy of “\(recording.title)” (\(preset.title))"
        library.questions.begin(on: window)
        defer { library.questions.end(on: window) }
        return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
    }

    // MARK: - Closing

    private func closeOrAsk() -> Bool {
        finishComposing()
        if closing != nil {
            library.questions.bringForward()
            return false
        }
        guard model.activity != nil || model.trim.isTrimmed || model.titleDraft != nil else { return true }
        Task { if await mayClose() { window.close() } }
        return false
    }

    /// Saves the title, and asks about work in progress and a trim that was not saved. Also used before quitting.
    func mayClose() async -> Bool {
        if let closing {
            // Quitting while the window is already being closed waits for the same answer.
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
        if let activity = model.activity {
            let isExport = activity.kind == .exporting
            let choice = await library.prompt.ask(
                isExport ? "Stop the export?" : "Stop trimming?",
                isExport
                    ? "The exported copy isn't finished yet. Your recording is not affected."
                    : "If you stop now, the recording stays as it was.",
                choices: [.init(title: "Continue"), .init(title: "Stop", isDestructive: true)],
                on: window
            )
            guard choice == 1 else { return false }
            await model.stopActivity()
            // Whoever stops a trim has decided against it.
            if !isExport { return true }
        }
        guard await commitTitle() else { return false }
        guard model.trim.isTrimmed, model.recording?.isMissing == false, let plan = await model.settledPlan() else {
            return true
        }
        let choice = await library.prompt.ask(
            "Trim the recording before closing?",
            Self.explanation(plan),
            choices: [.init(title: "Trim", isDestructive: true), .init(title: "Cancel"), .init(title: "Don't Trim")],
            on: window
        )
        switch choice {
        case 0: return await applyTrim()
        case 2: return true
        default: return false
        }
    }
}

extension ExportPreset {
    var title: String {
        switch self {
        case .original: "Original Quality"
        case .hd1080: "1080p"
        case .hd720: "720p, Small for Messaging"
        }
    }
}
