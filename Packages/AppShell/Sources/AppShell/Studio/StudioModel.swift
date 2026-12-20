import AVFoundation
import Observation
import StudioKit

/// State of one studio window: the edit, its preview, and saving. Knows nothing about windows.
@MainActor
@Observable
final class StudioModel {
    enum Outcome: Equatable {
        case done(URL)
        case cancelled
        case failed(String)
    }

    let document: StudioDocument
    @ObservationIgnored let player = AVPlayer()

    /// Why the preview can't be shown, ready to read.
    private(set) var previewProblem: String?
    /// The preview is being put together again after an edit.
    private(set) var isBuilding = false
    private(set) var isPlaying = false
    /// The edit is being saved as a movie.
    private(set) var isSaving = false
    /// Points per second on the timeline.
    var zoom: Double = 24

    @ObservationIgnored private let renderer: StudioRenderer
    @ObservationIgnored private var building: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<URL, any Error>?
    @ObservationIgnored private var builtRevision = -1
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var seekTarget: TimeInterval?

    static let zoomRange: ClosedRange<Double> = 2...200

    /// `cacheFolder` holds still movies of the pictures, and is deleted by `close()`.
    init(document: StudioDocument, cacheFolder: URL, isMuted: Bool) {
        self.document = document
        renderer = StudioRenderer(cacheFolder: cacheFolder)
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        observePlayer()
        followEdits()
    }

    /// Ends everything. The model can't be used afterwards.
    func close() {
        building?.cancel()
        saving?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observation = nil
        renderer.removeCache()
    }

    // MARK: - Preview

    /// Builds the preview again whenever the timeline changes.
    private func followEdits() {
        observeChanges(of: self) { model in
            _ = model.document.revision
        } then: { model in
            model.rebuild()
        }
    }

    private func rebuild() {
        guard document.revision != builtRevision else { return }
        building?.cancel()
        let (timeline, revision) = (document.timeline, document.revision)
        guard !timeline.isEmpty else {
            builtRevision = revision
            player.replaceCurrentItem(with: nil)
            previewProblem = nil
            isBuilding = false
            return
        }
        isBuilding = true
        building = Task { [weak self] in
            // Several quick edits, such as pressing a stepper, make one preview.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled else { return }
            do {
                let render = try await renderer.preview(timeline)
                guard !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: render.composition)
                item.videoComposition = render.videoComposition
                let wasPlaying = isPlaying
                player.replaceCurrentItem(with: item)
                builtRevision = revision
                previewProblem = nil
                seek(to: document.playhead)
                if wasPlaying { player.play() }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                player.replaceCurrentItem(with: nil)
                previewProblem = error.localizedDescription
            }
            isBuilding = false
        }
    }

    // MARK: - Playback

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying, self.seekTarget == nil, !self.isSeeking, time.isNumeric else { return }
                self.document.movePlayhead(to: time.seconds)
            }
        }
        observation = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = self.player.timeControlStatus != .paused
            }
        }
    }

    func togglePlayback() {
        guard player.currentItem != nil else { return }
        if player.timeControlStatus != .paused { return player.pause() }
        if document.playhead >= document.timeline.duration - 0.05 { seek(to: 0) }
        player.play()
    }

    func pause() { player.pause() }

    func step(by seconds: TimeInterval) {
        pause()
        seek(to: document.playhead + seconds)
    }

    /// Moves the playhead and shows the exact picture there. While one seek runs only the latest request waits, so
    /// dragging stays smooth.
    func seek(to time: TimeInterval) {
        document.movePlayhead(to: time)
        seekTarget = document.playhead
        if !isSeeking { seekNext() }
    }

    private func seekNext() {
        guard let target = seekTarget, player.currentItem != nil else {
            seekTarget = nil
            isSeeking = false
            return
        }
        seekTarget = nil
        isSeeking = true
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] _ in
            Task { @MainActor in self?.seekNext() }
        }
    }

    // MARK: - Edits that also move the picture

    /// Edits that move the playhead show the picture there.
    func edit(_ change: (StudioDocument) -> Void) {
        pause()
        change(document)
        seek(to: document.playhead)
    }

    func changeZoom(by factor: Double) {
        zoom = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    // MARK: - Saving

    /// Saves the edit as a new movie at `destination`, which must not exist yet.
    func save(to destination: URL) async -> Outcome {
        guard !isSaving else { return .cancelled }
        guard !document.timeline.isEmpty else { return .failed(StudioError.emptyTimeline.localizedDescription) }
        pause()
        isSaving = true
        defer {
            isSaving = false
            saving = nil
        }
        // Keeps the Mac awake, and macOS from slowing down an app without visible windows.
        let token = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Saving an edited video")
        defer { ProcessInfo.processInfo.endActivity(token) }
        let timeline = document.timeline
        let task = Task { [renderer] in
            try await renderer.save(timeline, to: destination)
            return destination
        }
        saving = task
        do {
            let url = try await task.value
            // Edits made meanwhile are not in the movie.
            if document.timeline == timeline { document.markSaved() }
            return .done(url)
        } catch {
            return task.isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
    }

    func cancelSaving() { saving?.cancel() }

    /// Cancels, and waits until unfinished files are gone.
    func stopSaving() async {
        let running = saving
        running?.cancel()
        _ = await running?.result
    }
}
