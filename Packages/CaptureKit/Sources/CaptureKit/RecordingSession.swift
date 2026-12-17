import CoreMedia
import CoreVideo
import Foundation

/// One recording, from preparing the capture to the finished file. Use a new session for every recording.
///
///     let session = RecordingSession(configuration: configuration, source: ScreenCaptureSource())
///     Task { for await event in session.events { ... } }
///     try await session.prepare()        // capture runs, levels arrive, nothing is written; show the countdown
///     try await session.beginWriting()
///     await session.pause(); await session.resume()
///     let recording = try await session.stop()
///
/// When recording ends by itself (display unplugged, disk error), the file is finalized right away, `events` sends
/// `.finishing(error)` at once and ends with `.stopped(error)`, and `stop()` returns the saved file. Keep the session
/// until `stop()` or `cancel()` has returned.
/// Saving a long recording takes a few seconds, on slow disks more, so show that it is being saved. Wait for `stop()`
/// before letting the app quit; if that is impossible, `RecordingRecovery` finds the file next time.
public actor RecordingSession {
    private enum State {
        case idle, preparing, ready, recording, paused
        /// Nothing more is recorded; `finishTask` has the outcome.
        case finishing
        /// Ended without a recording.
        case ended(RecordingError)
    }

    /// A frame from the source, kept because a still screen sends no others.
    private struct Frame {
        var pixels: CVPixelBuffer
        var time: CMTime
        var isWritten = false
    }

    // Samples and calls all run on this queue, in order of arrival.
    private let queue = DispatchSerialQueue(label: "com.raykibul.chalkcast.recording", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Everything the session reports. For one consumer; ends when the session is over.
    public nonisolated let events: AsyncStream<RecordingEvent>
    private let eventSink: AsyncStream<RecordingEvent>.Continuation

    /// Frame counters so far.
    public private(set) var statistics = RecordingStatistics()

    private let configuration: RecordingConfiguration
    private let source: any CaptureSource
    private let seams: Seams
    private let frameDuration: CMTime

    private var state = State.idle
    private var videoSize = CGSize.zero
    private var writer: MovieWriter?
    private var claim: InProgressClaim?
    private var timeline = RecordingTimeline()
    private var finishTask: Task<FinishedRecording, any Error>?
    private var ticker: Task<Void, Never>?

    /// What is on screen, also while nothing is recorded.
    private var latestFrame: Frame?
    /// What the recording shows at its current end. Differs from `latestFrame` while paused: what the screen shows
    /// during a pause must never get into the file.
    private var recordedFrame: Frame?
    /// File time of the last frame written.
    private var lastVideoTime: CMTime?
    /// File time at which the current segment still needs its first frame.
    private var unseededStart: CMTime?
    /// When writing was asked for, while no frame has arrived yet.
    private var requestedStart: CMTime?
    private var lastTick = CMTime.negativeInfinity

    private let microphoneNormalizer = AudioNormalizer(channels: 1)
    private var lastMicrophoneSample: CMTime?
    private var lastMicrophoneSignal: CMTime?
    private var hasWarnedAboutSilence = false
    private var isReplacingMicrophone = false
    private var isMicrophoneMuted = false
    private var loudestPeak: Float = 0
    private var lastLevelEvent = CMTime.negativeInfinity

    public init(configuration: RecordingConfiguration, source: any CaptureSource) {
        self.init(configuration: configuration, source: source, seams: Seams())
    }

    /// What tests replace.
    struct Seams: Sendable {
        var remux: Remuxer = convertForSharing
        /// How long `stop()` may take for a file of so many bytes, with so many seconds of sound to mix.
        var finishingLimit: @Sendable (Int64, TimeInterval) -> Duration = RecordingFiles.finishingLimit
        var encoderAcceptsVideo: @Sendable () -> Bool = { true }
    }

    init(configuration: RecordingConfiguration, source: any CaptureSource, seams: Seams) {
        self.configuration = configuration
        self.source = source
        self.seams = seams
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(configuration.preset.framesPerSecond))
        (events, eventSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(512))
    }

    deinit {
        ticker?.cancel()
        eventSink.finish()
        claim?.release()
    }

    // MARK: - Control

    /// Checks the output folder and starts the capture without writing. Throws `RecordingError`; the session is then
    /// over.
    public func prepare() async throws {
        guard case .idle = state else { throw RecordingError.invalidState }
        state = .preparing
        do {
            try RecordingFiles.prepareFolders(in: configuration.outputFolder)
            videoSize = try await source.start(configuration) { [weak self] output in self?.receive(output) }
        } catch {
            if case .preparing = state {
                end(with: error as? RecordingError ?? .captureStopped(error.localizedDescription), report: false)
            }
            await stopSource()
            throw endError ?? .invalidState
        }
        // Cancelled, or the capture died, while it was starting.
        guard case .preparing = state else {
            await stopSource()
            throw endError ?? .invalidState
        }
        do {
            try makeWriter()
        } catch {
            let failure = error as? RecordingError ?? .writingFailed(error.localizedDescription)
            end(with: failure, report: false)
            await stopSource()
            throw failure
        }
        state = .ready
        startTicker()
    }

    /// Done ahead of time because setting up the encoder can take half a second.
    private func makeWriter() throws {
        let name = RecordingFiles.baseName(title: configuration.title, date: Date())
        let (url, claim) = RecordingFiles.reserveInProgress(in: configuration.outputFolder, baseName: name)
        do {
            writer = try MovieWriter(
                url: url,
                size: videoSize,
                configuration: configuration,
                waitsForEncoder: !source.isRealTime,
                acceptsVideo: seams.encoderAcceptsVideo
            )
        } catch {
            try? FileManager.default.removeItem(at: url)
            claim.release()
            throw error
        }
        self.claim = claim
    }

    /// Starts recording. The file begins with what is on screen now.
    public func beginWriting() async throws {
        guard case .ready = state else { throw endError ?? .invalidState }
        state = .recording
        startSegment(at: source.now())
    }

    /// Pauses; what happens until `resume()` is not in the file. Does nothing unless recording.
    public func pause() {
        guard case .recording = state else { return }
        state = .paused
        requestedStart = nil
        seedSegment()  // now, because later the screen shows what is not recorded
        timeline.close(at: source.now())
    }

    /// Continues after `pause()`. Does nothing unless paused.
    public func resume() {
        guard case .paused = state else { return }
        state = .recording
        startSegment(at: source.now())
    }

    /// Ends the recording and returns the finished file, also when paused. Calling it again, or after the recording
    /// ended by itself, returns the same result. Throws `.nothingRecorded` when no frame had been recorded.
    ///
    /// Takes at most half a minute plus a tenth of a second per megabyte. When converting the file is not done by then,
    /// the complete `.mov` is returned instead.
    public func stop() async throws -> FinishedRecording {
        switch state {
        case .recording, .paused:
            beginFinishing(error: nil)
        case .idle, .preparing, .ready:
            end(with: .nothingRecorded, report: true)
            await stopSource()
        case .finishing, .ended:
            break
        }
        if let finishTask { return try await finishTask.value }
        throw endError ?? .invalidState
    }

    /// Stops and deletes the recording. Once `stop()` was called, or the recording ended by itself, the file is kept
    /// and this only waits for it.
    public func cancel() async {
        switch state {
        case .finishing:
            _ = await finishTask?.result
        case .ended:
            break
        case .idle, .preparing, .ready, .recording, .paused:
            end(with: .cancelled, report: false)
            await stopSource()
        }
    }

    /// Changes which windows of this app are in the video, for example when the camera bubble is switched on.
    public func updateVisibleWindows(_ ids: [CGWindowID]) async throws {
        try await source.updateVisibleWindows(ids)
    }

    /// Goes on with another microphone, or with the system default for nil. Throws when there is no microphone track or
    /// the source can't switch; the microphone in use then stays.
    public func useMicrophone(_ id: String?) async throws {
        guard configuration.capturesMicrophone, !isReplacingMicrophone else { throw RecordingError.noMicrophone }
        isReplacingMicrophone = true
        // The pause while switching is not a loss.
        lastMicrophoneSample = nil
        defer {
            isReplacingMicrophone = false
            lastMicrophoneSignal = lastMicrophoneSignal.map { _ in source.now() }
        }
        try await source.useMicrophone(id)
    }

    /// Records silence instead of the microphone.
    public func setMicrophoneMuted(_ isMuted: Bool) {
        guard configuration.capturesMicrophone, isMuted != isMicrophoneMuted else { return }
        isMicrophoneMuted = isMuted
        lastMicrophoneSignal = lastMicrophoneSignal.map { _ in source.now() }
        hasWarnedAboutSilence = false
        if isMuted { eventSink.yield(.level(AudioLevel(rms: 0, peak: 0))) }
    }

    private var endError: RecordingError? {
        if case .ended(let error) = state { error } else { nil }
    }

    private func end(with error: RecordingError, report: Bool) {
        state = .ended(error)
        ticker?.cancel()
        if let writer { discard(writer) }
        latestFrame = nil
        recordedFrame = nil
        if report { eventSink.yield(.stopped(error)) }
        eventSink.finish()
    }

    private func discard(_ writer: MovieWriter) {
        writer.cancel()
        self.writer = nil
        try? FileManager.default.removeItem(at: writer.url)
        claim?.release()
    }

    /// Stops the capture without letting it hold up anything for long.
    private func stopSource() async {
        _ = await outcome(of: Task { [source] in await source.stop() }, by: .now + .seconds(5))
    }

    // MARK: - Samples

    private nonisolated func receive(_ output: CaptureOutput) {
        queue.async { self.assumeIsolated { $0.handle(output) } }
    }

    private func handle(_ output: CaptureOutput) {
        switch output {
        case .video(let sample, let isComplete):
            let time = sample.buffer.presentationTimeStamp
            guard time.isNumeric else { return }
            if isComplete, let pixels = sample.buffer.imageBuffer { handleFrame(pixels, at: time) }
            tickIfDue(at: time)
        case .microphone(let sample):
            let time = sample.buffer.presentationTimeStamp
            guard time.isNumeric, let samples = microphoneNormalizer.convert(sample.buffer) else { return }
            guard !isMicrophoneMuted else {
                lastMicrophoneSample = time
                return tickIfDue(at: time)
            }
            meter(samples, at: time)
            writer?.appendMicrophone(samples, at: time, on: timeline)
            tickIfDue(at: time)
        case .systemAudio(let sample):
            let time = sample.buffer.presentationTimeStamp
            guard time.isNumeric else { return }
            writer?.appendSystemAudio(sample.buffer, on: timeline)
            tickIfDue(at: time)
        case .microphoneLost:
            replaceMicrophone()
        case .window(let place):
            eventSink.yield(.window(place))
        case .followsWindow(let follows):
            eventSink.yield(.warning(follows ? .windowFollowed : .windowNotFollowed))
        case .stopped(let error):
            captureEnded(error)
        }
    }

    private func captureEnded(_ error: RecordingError) {
        switch state {
        case .recording, .paused:
            beginFinishing(error: error)
        case .idle, .preparing, .ready:
            end(with: error, report: true)
            Task { await stopSource() }
        case .finishing, .ended:
            break
        }
    }

    // MARK: - Video

    private func startSegment(at time: CMTime) {
        lastMicrophoneSignal = time
        lastMicrophoneSample = lastMicrophoneSample.map { _ in time }
        if latestFrame == nil {
            requestedStart = time  // the file starts with the first frame
        } else {
            openSegment(at: time)
        }
    }

    private func openSegment(at time: CMTime) {
        requestedStart = nil
        timeline.open(at: time)
        // The file itself has to start with a picture, even if none could be written before a pause.
        unseededStart = lastVideoTime == nil ? .zero : timeline.segments.last?.fileStart
    }

    private func handleFrame(_ pixels: CVPixelBuffer, at time: CMTime) {
        // Frames that arrive out of order never replace newer content.
        if let latestFrame, time < latestFrame.time { return }
        if let requestedStart { openSegment(at: max(time, requestedStart)) }
        let frame = Frame(pixels: pixels, time: time)
        guard writer != nil, let fileTime = timeline.fileTime(for: time) else {
            if case .finishing = state { return }
            latestFrame = frame
            return
        }
        // The segment must begin with a picture: the one already on screen, or this one if it comes soon enough.
        var writeTime = fileTime
        if let start = unseededStart {
            if latestFrame != nil, fileTime - start > CMTimeMultiplyByRatio(frameDuration, multiplier: 3, divisor: 2) {
                seedSegment()
            } else {
                writeTime = start
            }
        }
        latestFrame = frame
        recordedFrame = frame
        write(pixels, at: writeTime, isRepeat: false)
    }

    /// Puts the current picture at the start of the segment if nothing is there yet.
    private func seedSegment() {
        guard let start = unseededStart, let latestFrame else { return }
        recordedFrame = latestFrame
        write(latestFrame.pixels, at: start, isRepeat: true)
    }

    /// Writes a frame at `time`, or just after the last one if `time` is not later: timestamps must increase, and
    /// dropping the frame could leave old content on screen for minutes.
    private func write(_ pixels: CVPixelBuffer, at time: CMTime, isRepeat: Bool, duration: CMTime = .invalid) {
        guard let writer else { return }
        let earliest = lastVideoTime.map { $0 + CMTime(value: 1, timescale: 1000) } ?? .zero
        let time = max(time, earliest)
        switch writer.appendVideo(pixels, at: time, duration: duration) {
        case .written:
            lastVideoTime = time
            unseededStart = nil
            if isRepeat { statistics.framesRepeated += 1 } else { statistics.framesWritten += 1 }
            if recordedFrame?.pixels === pixels { recordedFrame?.isWritten = true }
        case .encoderBusy:
            if !isRepeat { statistics.framesDropped += 1 }
        case .failed:
            captureEnded(writer.failure ?? .writingFailed("unknown error"))
        }
    }

    // MARK: - Regular upkeep

    private func startTicker() {
        ticker = Task { [weak self, source] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let now = source.now()
                guard let self else { return }
                await self.tick(at: now)
            }
        }
    }

    private func tickIfDue(at time: CMTime) {
        if time - lastTick >= CMTime(value: 1, timescale: 4) { tick(at: time) }
    }

    /// Keeps all tracks moving while the source has nothing to say, so that fragments are complete up to about a
    /// second ago whenever the app dies.
    private func tick(at now: CMTime) {
        guard now >= lastTick else { return }
        lastTick = now
        if case .paused = state, let start = unseededStart, let recordedFrame {
            // The encoder was too busy when the pause began.
            write(recordedFrame.pixels, at: start, isRepeat: true)
        }
        guard case .recording = state, let writer, timeline.isOpen, let fileNow = timeline.fileTime(for: now) else {
            return
        }
        if let failure = writer.failure { return captureEnded(failure) }

        let second = CMTime(value: 1, timescale: 1)
        // Stay behind the present: frames and sound for it may still be on their way.
        let margin = CMTime(value: 1, timescale: 2)
        if let start = unseededStart {
            if fileNow - start > margin { seedSegment() }
        } else if let frame = recordedFrame, !frame.isWritten {
            write(frame.pixels, at: timeline.fileTime(for: frame.time) ?? .zero, isRepeat: true)
        } else if let frame = recordedFrame, let lastVideoTime, fileNow - margin - lastVideoTime >= second {
            write(frame.pixels, at: fileNow - margin, isRepeat: true)
        }
        writer.fillAudio(to: fileNow - second, slack: margin)

        eventSink.yield(.duration(fileNow.seconds))
        checkMicrophone(at: now)
    }

    // MARK: - Microphone

    private func meter(_ samples: [Float], at time: CMTime) {
        lastMicrophoneSample = time
        let level = AudioLevel(samples: samples)
        if level.peak > Self.silencePeak {
            lastMicrophoneSignal = time
            if hasWarnedAboutSilence {
                hasWarnedAboutSilence = false
                eventSink.yield(.warning(.microphoneSignalReturned))
            }
        }
        loudestPeak = max(loudestPeak, level.peak)
        if time - lastLevelEvent >= CMTime(value: 1, timescale: 15) {
            lastLevelEvent = time
            eventSink.yield(.level(AudioLevel(rms: level.rms, peak: loudestPeak)))
            loudestPeak = 0
        }
    }

    /// -70 dBFS. Even a quiet room is louder; a muted microphone is not.
    private static let silencePeak: Float = 0.000316

    private func checkMicrophone(at now: CMTime) {
        guard configuration.capturesMicrophone else { return }
        if let last = lastMicrophoneSample, (now - last).seconds > 3 {
            // It delivered sound and then stopped, without the system saying why.
            replaceMicrophone()
        }
        if let last = lastMicrophoneSignal, !hasWarnedAboutSilence, !isMicrophoneMuted, (now - last).seconds >= 10 {
            hasWarnedAboutSilence = true
            eventSink.yield(.warning(.microphoneSilent))
        }
    }

    private func replaceMicrophone() {
        guard !isReplacingMicrophone else { return }
        switch state {
        case .preparing, .ready, .recording, .paused: break
        case .idle, .finishing, .ended: return
        }
        isReplacingMicrophone = true
        lastMicrophoneSample = nil
        Task {
            var switched = true
            do { try await source.useDefaultMicrophone() } catch { switched = false }
            isReplacingMicrophone = false
            eventSink.yield(.warning(.microphoneLost(switchedToDefault: switched)))
        }
    }

    // MARK: - Finishing

    /// Fixes the end of the recording at this moment and starts writing the rest of the file.
    private func beginFinishing(error: RecordingError?) {
        let now = source.now()
        // While paused, `latestFrame` is not part of the recording.
        if case .recording = state, unseededStart != nil { recordedFrame = latestFrame }
        timeline.close(at: now)
        state = .finishing
        eventSink.yield(.finishing(error))
        requestedStart = nil
        ticker?.cancel()
        let size = writer.map { RecordingFiles.size(of: $0.url) } ?? 0
        let mixes = configuration.capturesMicrophone && configuration.capturesSystemAudio
        let secondsToMix = mixes ? timeline.duration(at: now).seconds : 0
        let deadline = ContinuousClock.now + seams.finishingLimit(size, secondsToMix)
        finishTask = Task {
            do {
                let recording = try await finish(drains: error == nil, by: deadline)
                eventSink.yield(.stopped(error))
                eventSink.finish()
                return recording
            } catch {
                eventSink.yield(.stopped(error as? RecordingError ?? .writingFailed(error.localizedDescription)))
                eventSink.finish()
                throw error
            }
        }
    }

    private func finish(drains: Bool, by deadline: ContinuousClock.Instant) async throws -> FinishedRecording {
        guard let writer, let claim else { throw RecordingError.invalidState }
        let end = max(timeline.duration(at: .positiveInfinity), frameDuration)
        if drains, source.isRealTime, !timeline.segments.isEmpty {
            // The last words are still on their way from the microphone.
            for step in 0..<20 where step < 5 || !writer.hasAudio(upTo: end) {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        // From here on samples are ignored.
        self.writer = nil
        Task { await source.stop() }

        if timeline.segments.isEmpty {
            discard(writer)
            throw RecordingError.nothingRecorded
        }
        let movie = writer.url
        let library = configuration.outputFolder
        let completion = Task {
            await writeLastFrame(to: writer, end: end, by: deadline)
            writer.fillAudio(to: end)
            try await writer.finish(at: end, by: deadline)
        }
        let url: URL
        do {
            switch await outcome(of: completion, by: deadline) {
            case .success:
                url = try await RecordingFiles.publish(movie, into: library, by: deadline, remux: seams.remux)
            case .failure(let error):
                throw error
            case nil:
                // All fragments are on disk, and the writer completes the file wherever it is moved.
                log.error("Finishing the mov takes too long, handing it over as it is")
                let name = movie.deletingPathExtension().lastPathComponent
                url = try RecordingFiles.move(movie, into: library, baseName: name)
            }
        } catch {
            // The movie stays for recovery, but not before the writer has let go of it.
            Task {
                _ = await completion.result
                claim.release()
            }
            throw error as? RecordingError ?? .writingFailed(error.localizedDescription)
        }
        claim.release()
        return FinishedRecording(url: url, duration: end.seconds, videoSize: videoSize, statistics: statistics)
    }

    /// Repeats the last frame right before `end`, so that the video track is as long as the recording even if the
    /// screen has not changed for an hour.
    private func writeLastFrame(to writer: MovieWriter, end: CMTime, by deadline: ContinuousClock.Instant) async {
        guard let frame = recordedFrame else { return }
        latestFrame = nil
        recordedFrame = nil
        // Stopped within moments of a start or resume: that stretch still needs its picture.
        if let start = unseededStart, start < end {
            await writer.waitForVideo(by: deadline)
            if writer.appendVideo(frame.pixels, at: start, duration: .invalid) == .written { lastVideoTime = start }
        }
        let time = end - frameDuration
        if let lastVideoTime, lastVideoTime >= time { return }
        await writer.waitForVideo(by: deadline)
        if writer.appendVideo(frame.pixels, at: max(time, .zero), duration: frameDuration) == .written {
            statistics.framesRepeated += 1
        }
    }
}
