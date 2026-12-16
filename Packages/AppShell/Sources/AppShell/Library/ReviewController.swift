import AppKit
import LibraryKit
import UniformTypeIdentifiers

/// A review window: the questions and panels around a `ReviewModel`.
@MainActor
final class ReviewController {
    let model: ReviewModel
    private(set) var hosted: HostedWindow!
    private unowned let library: LibraryCoordinator
    private var isAsking = false
    /// A new recording starts with its title selected, ready to be named. Otherwise Space plays right away.
    let startsWithTitle: Bool

    var window: NSWindow { hosted.window }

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
        hosted.shouldClose = { [weak self] in self?.closeOrAsk() ?? true }
        followRecording()
    }

    /// Title and file of the window follow the recording.
    private func followRecording() {
        let recording = withObservationTracking {
            model.recording
        } onChange: { [weak self] in
            Task { @MainActor in self?.followRecording() }
        }
        guard let recording else { return }
        window.title = recording.title
        window.representedURL = recording.isMissing ? nil : recording.url
        model.reload()
    }

    // MARK: - Actions

    func rename(to title: String) async { await library.rename(model.id, to: title, on: window) }
    func delete() async { await library.delete([model.id], on: window) }
    func revealInFinder() { library.revealInFinder([model.id]) }
    func copyFile() { library.copyFiles([model.id]) }
    func openFolder() { library.openFolder() }

    /// Says what will be kept and asks, since the rest is lost. Returns whether the recording was trimmed.
    @discardableResult
    func saveTrim() async -> Bool {
        guard model.canEdit, !isAsking, let plan = await model.settledPlan() else { return false }
        isAsking = true
        let choice = await library.prompt.ask(
            "Trim this recording?",
            Self.explanation(plan),
            choices: [.init(title: "Trim", isDestructive: true), .init(title: "Cancel")],
            on: window
        )
        isAsking = false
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
            await explain("The recording couldn't be trimmed", reason)
        }
        return outcome == .done
    }

    /// Asks where to save, then exports.
    func export(_ preset: ExportPreset) async {
        guard model.canEdit, let recording = model.recording else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = Exporter.suggestedFileName(for: recording.url, preset: preset)
        panel.prompt = "Export"
        panel.message = "Export a copy of “\(recording.title)” (\(preset.title))"
        guard await panel.beginSheetModal(for: window) == .OK, let destination = panel.url else { return }
        await export(preset, to: destination)
    }

    func export(_ preset: ExportPreset, to destination: URL) async {
        if case .failed(let reason) = await model.export(preset, to: destination) {
            await explain("The recording couldn't be exported", reason)
        }
    }

    private func explain(_ title: String, _ reason: String) async {
        _ = await library.prompt.ask(title, reason, choices: [.init(title: "OK")], on: window)
    }

    // MARK: - Closing

    private func closeOrAsk() -> Bool {
        guard model.activity != nil || model.trim.isTrimmed else { return true }
        Task { if await mayClose() { window.close() } }
        return false
    }

    /// Asks about work in progress and a trim that was not saved. Also used before quitting.
    func mayClose() async -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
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
            return true
        }
        guard model.trim.isTrimmed, let plan = await model.settledPlan() else { return true }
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
