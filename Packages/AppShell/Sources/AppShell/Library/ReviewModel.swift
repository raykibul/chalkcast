import AVFoundation
import LibraryKit
import Observation

/// State of one review window: playback, the chosen trim, and work in progress. Knows nothing about windows.
@MainActor
@Observable
final class ReviewModel {
    struct Activity: Equatable {
        enum Kind { case trimming, exporting }
        var kind: Kind
        var progress: Double = 0
    }

    struct Frame: Identifiable, Sendable {
        /// Position in the strip.
        let id: Int
        let image: CGImage
    }

    enum Outcome: Equatable {
        case done, cancelled
        case failed(String)
    }

    let id: UUID
    @ObservationIgnored let player = AVPlayer()

    /// A title that was typed but not saved yet.
    var titleDraft: String?
    private(set) var trim: TrimSelection
    /// What the trim will really keep. Nil while it is being worked out, or when nothing is trimmed.
    private(set) var plan: TrimPlan?
    private(set) var planProblem: String?
    /// Cut exactly at the chosen start, by converting the video.
    private(set) var isExact = false

    private(set) var currentTime: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var playbackProblem: String?
    private(set) var frames: [Frame] = []
    private(set) var activity: Activity?
    /// The last file exported from this window.
    private(set) var exported: URL?

    nonisolated static let frameCount = 16

    @ObservationIgnored private weak var library: LibraryCoordinator?
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var planning: Task<Void, Never>?
    @ObservationIgnored private var frameLoading: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, any Error>?
    @ObservationIgnored private var seekTarget: TimeInterval?
    @ObservationIgnored private var isSeeking = false

    init?(id: UUID, library: LibraryCoordinator) {
        guard let recording = library.summary(id) else { return nil }
        self.id = id
        self.library = library
        trim = TrimSelection(duration: recording.duration)
        // Test runs stay silent.
        player.isMuted = library.services.configuration.sandboxFolder != nil
        player.actionAtItemEnd = .pause
        observePlayer()
        load(recording)
    }

    /// Nil once the recording has left the library.
    var recording: RecordingSummary? { library?.summary(id) }

    var canEdit: Bool { activity == nil && recording?.isMissing == false }

    // MARK: - File

    /// Follows the recording when its file was renamed, replaced, lost or found.
    func reload() {
        guard let recording else { return releaseFile() }
        guard !recording.isMissing else { return releaseFile() }
        guard recording.url != loadedURL || abs(recording.duration - trim.duration) > 0.01 else { return }
        load(recording)
    }

    private func load(_ recording: RecordingSummary, isNew: Bool = false) {
        guard !recording.isMissing else { return }
        let sameContent = !isNew && hasLoaded && abs(recording.duration - trim.duration) < 0.01
        hasLoaded = true
        let time = sameContent ? currentTime : 0
        loadedURL = recording.url
        playbackProblem = nil
        // Creating the item returns at once; AVFoundation reads the file in the background.
        player.replaceCurrentItem(with: AVPlayerItem(asset: AVURLAsset(url: recording.url)))
        if !sameContent {
            trim = TrimSelection(duration: recording.duration)
            frames = []
            currentTime = 0
            isExact = false
        }
        // Both may have been reading the file under its old name.
        replan()
        if frames.count < Self.frameCount { loadFrames(recording) }
        limitPlayback()
        if time > 0 { seek(to: time) }
    }

    private func loadFrames(_ recording: RecordingSummary) {
        frameLoading?.cancel()
        frames = []
        frameLoading = Task { [weak self] in
            for await frame in Self.frames(of: recording.url, duration: recording.duration) {
                guard !Task.isCancelled else { return }
                self?.frames.append(frame)
            }
        }
    }

    /// Evenly spaced pictures, in the order in which they get ready.
    private nonisolated static func frames(of movie: URL, duration: TimeInterval) -> AsyncStream<Frame> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 240, height: 240)
                let step = duration / Double(frameCount)
                // Anything within the tile's own stretch of time will do, which is quick even in an hour of video.
                let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                let times = (0..<frameCount).map {
                    CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600)
                }
                var failed: [Int] = []
                for await result in generator.images(for: times) {
                    guard !Task.isCancelled else { break }
                    guard let index = times.firstIndex(of: result.requestedTime) else { continue }
                    if let image = try? result.image {
                        continuation.yield(Frame(id: index, image: image))
                    } else {
                        failed.append(index)
                    }
                }
                // Where nothing moved, several tiles share a frame, and reading them together sometimes fails with "cannot
                // decode". Reading them one by one works.
                for index in failed where !Task.isCancelled {
                    if let image = try? await generator.image(at: times[index]).image {
                        continuation.yield(Frame(id: index, image: image))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Lets go of the file, before it is moved to the Trash for example.
    func releaseFile() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        loadedURL = nil
    }

    /// Ends everything. The model can't be used afterwards.
    func close() {
        cancelActivity()
        planning?.cancel()
        frameLoading?.cancel()
        releaseFile()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations = []
    }

    // MARK: - Playback

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.seekTarget == nil, !self.isSeeking, time.isNumeric else { return }
                self.currentTime = min(time.seconds, self.trim.duration)
            }
        }
        observations = [
            player.observe(\.timeControlStatus) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.isPlaying = self.player.timeControlStatus != .paused
                }
            },
            player.observe(\.currentItem?.status) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, let item = self.player.currentItem, item.status == .failed else { return }
                    self.playbackProblem = LibraryError.notAMovie.localizedDescription
                }
            },
        ]
    }

    /// The part that plays: what a trim would keep, so that the teacher hears and sees the result beforehand.
    private var playableRange: ClosedRange<TimeInterval> {
        let start = min(plan?.keptRange.start.seconds ?? trim.start, trim.start)
        return start...max(start, trim.end)
    }

    func togglePlayback() {
        guard player.currentItem != nil else { return }
        if player.timeControlStatus != .paused { return player.pause() }
        let range = playableRange
        if currentTime < range.lowerBound || currentTime >= range.upperBound - 0.05 { seek(to: range.lowerBound) }
        player.play()
    }

    func pause() { player.pause() }

    func step(by seconds: TimeInterval) {
        pause()
        seek(to: currentTime + seconds)
    }

    /// Shows the exact picture at `time`. While one seek runs only the latest request waits, so dragging stays smooth.
    func seek(to time: TimeInterval) {
        currentTime = min(max(0, time), trim.duration)
        seekTarget = currentTime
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

    private func limitPlayback() {
        player.currentItem?.forwardPlaybackEndTime =
            trim.end < trim.duration ? CMTime(seconds: trim.end, preferredTimescale: 600) : .invalid
    }

    // MARK: - Trimming

    func moveTrimStart(to time: TimeInterval) {
        guard canEdit else { return }
        pause()
        exported = nil
        trim.moveStart(to: time)
        seek(to: trim.start)
        replan()
    }

    func moveTrimEnd(to time: TimeInterval) {
        guard canEdit else { return }
        pause()
        exported = nil
        trim.moveEnd(to: time)
        seek(to: trim.end)
        limitPlayback()
        replan()
    }

    func resetTrim() {
        trim = TrimSelection(duration: trim.duration)
        isExact = false
        limitPlayback()
        replan()
    }

    func setExact(_ exact: Bool) {
        isExact = exact
        replan()
    }

    private var method: TrimMethod { isExact ? .reencode : .passthrough }

    /// Waits a moment, because handles send many changes while they move.
    private func replan() {
        planning?.cancel()
        planProblem = nil
        guard trim.isTrimmed, recording?.isMissing == false else {
            plan = nil
            return
        }
        // The old plan stays while only the method or a handle changes a little, unless it is plainly wrong.
        if let plan, plan.method != method || plan.requestedRange.start.seconds != trim.start { self.plan = nil }
        let (range, method) = (trim.timeRange, method)
        planning = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let url = self?.recording?.url else { return }
            do {
                let plan = try await Trimmer.plan(for: url, keeping: range, method: method)
                guard !Task.isCancelled else { return }
                self?.plan = plan
            } catch LibraryError.needsReencoding where method == .passthrough {
                guard !Task.isCancelled else { return }
                self?.setExact(true)
            } catch {
                guard !Task.isCancelled else { return }
                self?.planProblem = error.localizedDescription
            }
        }
    }

    /// The plan for the trim as it is now, once it is known.
    func settledPlan() async -> TrimPlan? {
        while let planning {
            await planning.value
            if self.planning == planning { break }
        }
        return plan
    }

    /// Replaces the recording by its trimmed version.
    func applyTrim() async -> Outcome {
        guard recording?.isMissing == false else { return .failed(LibraryError.fileMissing.localizedDescription) }
        guard canEdit, trim.isTrimmed, let library else { return .cancelled }
        pause()
        let (range, method) = (trim.timeRange, method)
        let outcome = await run(.trimming) { [id] progress in
            try await library.trim(id, keeping: range, method: method, progress: progress)
        }
        if outcome == .done {
            if let recording { load(recording, isNew: true) }
        }
        return outcome
    }

    // MARK: - Exporting

    func export(_ preset: ExportPreset, to destination: URL) async -> Outcome {
        guard canEdit, let url = recording?.url else { return .cancelled }
        exported = nil
        let outcome = await run(.exporting) { progress in
            try await Exporter.export(url, preset: preset, to: destination, progress: progress)
        }
        if outcome == .done { exported = destination }
        return outcome
    }

    func cancelActivity() { work?.cancel() }

    /// Cancels, and waits until unfinished files are gone.
    func stopActivity() async {
        let running = work
        running?.cancel()
        _ = await running?.result
    }

    func dismissExported() { exported = nil }

    private func run(
        _ kind: Activity.Kind,
        _ operation: @escaping @MainActor (@escaping @Sendable (Double) -> Void) async throws -> Void
    ) async -> Outcome {
        activity = Activity(kind: kind)
        // Keeps the Mac awake, and macOS from slowing down an app without visible windows.
        let token = ProcessInfo.processInfo.beginActivity(
            options: .userInitiated,
            reason: "Saving a recording"
        )
        defer {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
            work = nil
        }
        let report: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor in
                guard let self, let current = self.activity, current.kind == kind else { return }
                self.activity?.progress = max(current.progress, progress)
            }
        }
        let task = Task { try await operation(report) }
        work = task
        do {
            try await task.value
            return .done
        } catch {
            return task.isCancelled || error is CancellationError ? .cancelled : .failed(error.localizedDescription)
        }
    }
}
