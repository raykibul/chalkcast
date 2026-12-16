import AppKit
import CaptureKit
import Observation
import PlatformKit

/// Recording flow from permission check to finished file.
///
/// `AppState.recordingPhase` says where the flow is; only this class changes it. One `Run` lives from preparing to the
/// finished file, and whatever arrives for an earlier one is ignored.
@MainActor
@Observable
final class RecordingCoordinator: FeatureCoordinator {
    private struct Run {
        let id = UUID()
        let session: RecordingSession
        let target: ResolvedTarget
        let folder: URL
    }

    enum StopReason: Equatable {
        case teacher
        case timeLimit
        case diskFull
        case quitting
        /// The capture ended by itself.
        case ended(RecordingError)
    }

    // MARK: What the controls show

    /// Whole seconds in the file so far.
    private(set) var elapsedSeconds = 0
    /// Whether the running recording has a microphone track.
    private(set) var recordsMicrophone = false
    /// What is wrong right now, newest last. Stays listed when the teacher closes the notice.
    private(set) var problems: [RecordingProblem] = []
    private(set) var microphones: [Microphone] = []
    private(set) var microphoneMode = MicrophoneMode.standard
    let meter = LevelMeterModel()
    let targets: RecordingTargets

    // MARK: Windows

    @ObservationIgnored let countdown: Countdown
    @ObservationIgnored let notices: RecordingNotices
    @ObservationIgnored let dialog: RecordingDialogPresenter
    @ObservationIgnored let fixIt: FixItWindow
    @ObservationIgnored let regionSelector: RegionSelector
    @ObservationIgnored private(set) lazy var picker = TargetPickerWindow(services: services, recording: self)
    @ObservationIgnored let clicks: ClickHighlighter
    @ObservationIgnored private let regionFrame: RegionFrame

    @ObservationIgnored let environment: RecordingEnvironment
    @ObservationIgnored unowned let services: AppServices

    // MARK: Work in progress

    private var run: Run? {
        didSet {
            services.captureExclusions.apply =
                run == nil
                ? nil
                : { [weak self] in
                    self?.updateExclusions()
                    await self?.exclusionUpdate?.value
                }
        }
    }
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Why the capture ended while the countdown was running.
    @ObservationIgnored private var startFailure: RecordingError?
    @ObservationIgnored private var finishTask: Task<Void, Never>?
    @ObservationIgnored private var discardTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var monitors: [Task<Void, Never>] = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var exclusionUpdate: Task<Void, Never>?
    @ObservationIgnored private var needsExclusionUpdate = false
    @ObservationIgnored private var hasAnnouncedTimeLimit = false
    /// Where the last recording went, for the self-test.
    @ObservationIgnored private(set) var lastRecording: FinishedRecording?

    init(services: AppServices, environment: RecordingEnvironment? = nil) {
        let environment = environment ?? .standard(for: services.configuration)
        let exclusions = services.captureExclusions
        let orderFront = environment.orderFront
        self.services = services
        self.environment = environment
        targets = RecordingTargets(
            settings: services.settings,
            catalog: environment.catalog,
            displays: environment.displays
        )
        countdown = Countdown(exclusions: exclusions, beat: environment.countdownBeat, orderFront: orderFront)
        notices = RecordingNotices(exclusions: exclusions, orderFront: orderFront)
        dialog = RecordingDialogPresenter(exclusions: exclusions, orderFront: orderFront)
        fixIt = FixItWindow(exclusions: exclusions, orderFront: orderFront)
        regionSelector = RegionSelector(exclusions: exclusions, orderFront: orderFront)
        clicks = ClickHighlighter(orderFront: orderFront)
        regionFrame = RegionFrame(exclusions: exclusions, orderFront: orderFront)
    }

    var phase: RecordingPhase { services.state.recordingPhase }
    var isRecording: Bool { phase == .recording || phase == .paused }

    /// Where recordings are saved.
    var folder: URL { services.configuration.libraryFolder ?? services.settings.libraryFolder }

    // MARK: Feature

    func start() {
        services.hotkeys.setHandler(for: .toggleRecording) { [weak self] in self?.toggle() }
        services.hotkeys.setHandler(for: .togglePause) { [weak self] in self?.togglePause() }
        followExclusions()
        tasks = [
            Task { [weak self, list = environment.microphones] in
                self?.microphones = await Task.detached { list() }.value
                guard self?.services.configuration.usesRealCameraAndMicrophone == true else { return }
                for await devices in MicrophoneDevices.changes() {
                    self?.microphones = devices.map { Microphone(id: $0.id, name: $0.name) }
                }
            },
            Task { [weak self] in
                let changes = NotificationCenter.default.notifications(
                    named: NSApplication.didChangeScreenParametersNotification
                )
                for await _ in changes.map({ _ in () }) { self?.targets.refreshDisplays() }
            },
        ]
        // Another copy of the app may be writing to the same folder at this moment.
        if services.configuration.selfTestFolder == nil, !Self.isAnotherCopyRunning(services.configuration) {
            tasks.append(Task { [weak self] in await self?.offerRecovery() })
        }
    }

    func stop() {
        for task in tasks + monitors { task.cancel() }
        tasks = []
        monitors = []
        clicks.stop()
        regionFrame.hide()
        regionSelector.cancel()
        fixIt.close()
        picker.close()
        notices.removeAll()
        dialog.close()
    }

    /// Saves a running recording. Never refuses: what can't be saved now is offered for recovery at the next launch.
    func prepareToQuit() async -> Bool {
        regionSelector.cancel()
        startTask?.cancel()
        await startTask?.value
        stopRecording(.quitting)
        await finishTask?.value
        await discardTask?.value
        await recoveryTask?.value
        return true
    }

    func selfTest(_ test: SelfTest) async throws { try await runSelfTest(test) }

    // MARK: Starting

    /// ⌥⌘R.
    func toggle() {
        switch phase {
        case .notRecording: startRecording()
        case .preparing, .countdown: cancelStart()
        case .recording, .paused: stopRecording()
        case .finalizing: break
        }
    }

    /// Starts with the target and settings used last. Opens a window instead when something is missing.
    func startRecording(withoutMicrophone: Bool = false) {
        guard startTask == nil, finishTask == nil, services.state.transitionRecording(to: .preparing) else { return }
        regionSelector.cancel()
        picker.close()
        fixIt.close()
        dialog.close()
        notices.removeAll()
        problems = []
        startFailure = nil
        startTask = Task {
            await discardTask?.value
            let next = await attempt(withoutMicrophone: withoutMicrophone)
            startTask = nil
            // Only now is the flow ready for another attempt.
            next?()
        }
    }

    func cancelStart() { startTask?.cancel() }

    /// Returns what to show when the recording did not start.
    private func attempt(withoutMicrophone: Bool) async -> (@MainActor () -> Void)? {
        let settings = services.settings
        let wantsMicrophone = settings.recordsMicrophone && !withoutMicrophone && environment.allowsMicrophone
        let found = await preflight(wantsMicrophone: wantsMicrophone)
        guard !Task.isCancelled else { return abandon() }
        guard found.isEmpty else {
            return abandon { self.showFixIt(found, wantsMicrophone: wantsMicrophone) }
        }

        let target: ResolvedTarget
        do {
            switch try await targets.resolve() {
            case .ready(let resolved): target = resolved
            case .needsChoice(let reason): return abandon { self.picker.show(reason: reason) }
            }
        } catch {
            return abandon { self.showStartError(error) }
        }
        guard !Task.isCancelled else { return abandon() }

        notices.area = target.display.visibleFrame
        let folder = folder
        let session = RecordingSession(
            configuration: RecordingConfiguration(
                target: target.capture,
                preset: settings.value(\.qualityPreset, default: QualityPreset.standard),
                codec: settings.value(\.videoCodec, default: VideoCodec.hevc),
                capturesMicrophone: wantsMicrophone,
                microphoneID: settings.microphoneID,
                capturesSystemAudio: settings.recordsSystemAudio,
                showsCursor: settings.showsCursor,
                excludedWindowIDs: Array(services.captureExclusions.windowIDs),
                outputFolder: folder
            ),
            source: environment.makeSource()
        )
        let run = Run(session: session, target: target, folder: folder)
        self.run = run
        recordsMicrophone = wantsMicrophone
        elapsedSeconds = 0
        hasAnnouncedTimeLimit = false
        meter.reset()
        listen(to: run)

        do {
            try await session.prepare()
            // Windows may have opened since the list above was made.
            updateExclusions()
            try checkStart()
            let seconds = settings.countdown.rawValue
            if seconds > 0 {
                services.state.transitionRecording(to: .countdown)
                if case .region = target.capture { regionFrame.show(around: target.area) }
                _ = await countdown.run(
                    seconds: seconds,
                    target: target,
                    meter: wantsMicrophone ? meter : nil,
                    cancel: { [weak self] in self?.cancelStart() }
                )
                try checkStart()
            }
            try await session.beginWriting()
            try checkStart()
        } catch {
            let failure = startFailure ?? error
            self.run = nil
            regionFrame.hide()
            await session.cancel()
            return failure is CancellationError ? abandon() : abandon { self.showStartError(failure) }
        }
        services.state.transitionRecording(to: .recording)
        monitor(run)
        return nil
    }

    private func checkStart() throws {
        if let startFailure { throw startFailure }
        try Task.checkCancellation()
    }

    private func abandon(then next: (@MainActor () -> Void)? = nil) -> (@MainActor () -> Void)? {
        services.state.transitionRecording(to: .notRecording)
        return next
    }

    private func preflight(wantsMicrophone: Bool) async -> [PreflightProblem] {
        let list = environment.microphones
        // A chosen microphone that is gone is replaced by the default one, so any will do.
        let hasMicrophone = wantsMicrophone ? await Task.detached { !list().isEmpty }.value : true
        return await Preflight.problems(
            permissions: services.permissions,
            folder: folder,
            wantsMicrophone: wantsMicrophone,
            hasMicrophone: hasMicrophone,
            freeBytes: environment.freeBytes
        )
    }

    private func showStartError(_ error: any Error) {
        switch error as? RecordingError {
        case .screenRecordingNotPermitted:
            showFixIt([.screenRecording], wantsMicrophone: services.settings.recordsMicrophone)
        case .microphoneNotPermitted:
            showFixIt([.microphoneAccess(canAsk: false)], wantsMicrophone: true)
        case .noMicrophone: showFixIt([.noMicrophone], wantsMicrophone: true)
        case .folderNotWritable: showFixIt([.folderNotWritable], wantsMicrophone: false)
        case .targetUnavailable:
            picker.show(reason: "What you chose to record is no longer there.")
        case .captureStoppedByUser: break
        default:
            dialog.show(
                RecordingDialog(
                    symbol: "exclamationmark.triangle",
                    title: "The recording could not start",
                    message: error.localizedDescription,
                    buttons: [
                        .init(title: "Cancel", role: .cancel),
                        .init(title: "Try Again", role: .preferred) { [weak self] in self?.startRecording() },
                    ]
                ),
                on: nil
            )
        }
    }

    private func showFixIt(_ problems: [PreflightProblem], wantsMicrophone: Bool) {
        showFixIt(
            problems,
            goal: "Start Recording",
            check: { [weak self] in await self?.preflight(wantsMicrophone: wantsMicrophone) ?? [] },
            proceed: { [weak self] in self?.startRecording(withoutMicrophone: $0) }
        )
    }

    private func showFixIt(
        _ problems: [PreflightProblem],
        goal: String,
        check: @escaping () async -> [PreflightProblem],
        proceed: @escaping (Bool) -> Void
    ) {
        // The drawing overlay would catch the clicks meant for this window.
        if services.state.annotationMode == .draw { services.annotation.setMode(.pointer) }
        let permissions = services.permissions
        fixIt.show(
            problems,
            goal: goal,
            actions: FixItWindow.Actions(
                check: check,
                request: { [weak self] permission in Task { await self?.services.onboarding.ask(for: permission) } },
                openSettings: { permissions.openSystemSettings(for: $0) },
                quitAndReopen: { [weak self] in self?.services.onboarding.quitAndReopen() },
                chooseFolder: services.configuration.libraryFolder == nil
                    ? { [weak self] in self?.chooseFolder() } : nil,
                proceed: { [weak self] in
                    self?.fixIt.close()
                    proceed($0)
                }
            )
        )
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = services.settings.libraryFolder
        panel.prompt = "Save Recordings Here"
        NSApp.activate()
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.services.settings.libraryFolder = url }
        }
    }

    // MARK: While recording

    private func listen(to run: Run) {
        Task { [weak self] in
            for await event in run.session.events {
                guard let self, self.run?.id == run.id else { return }
                handle(event)
            }
        }
    }

    private func handle(_ event: RecordingEvent) {
        switch event {
        case .level(let level): meter.update(level)
        case .duration(let seconds):
            if Int(seconds) != elapsedSeconds { elapsedSeconds = Int(seconds) }
            checkTimeLimit(at: seconds)
        case .warning(.microphoneSilent): add(.microphoneSilent)
        case .warning(.microphoneSignalReturned): clear(.microphoneSilent)
        case .warning(.microphoneLost(let switched)):
            clear(.microphoneLost(switchedToDefault: !switched))
            add(.microphoneLost(switchedToDefault: switched))
        case .stopped(let error):
            switch phase {
            case .recording, .paused: stopRecording(error.map { .ended($0) } ?? .teacher)
            case .preparing, .countdown:
                startFailure = error
                startTask?.cancel()
            case .notRecording, .finalizing: break
            }
        }
    }

    private func monitor(_ run: Run) {
        let disk = DiskSpaceMonitor(freeBytes: environment.freeBytes)
        let interval = environment.diskCheckInterval
        monitors = [
            Task { [weak self] in
                for await event in disk.events(for: run.folder, interval: interval) {
                    guard !Task.isCancelled else { return }
                    self?.handle(event)
                }
            },
            Task { [weak self] in
                var last = RecordingStatistics()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    let current = await run.session.statistics
                    guard !Task.isCancelled, let self else { return }
                    refreshMicrophoneMode()
                    let dropped = current.framesDropped - last.framesDropped
                    let written = current.framesWritten - last.framesWritten
                    last = current
                    // A single lost frame is invisible; one in twenty is not.
                    if dropped * 19 > written { add(.droppingFrames) } else { clear(.droppingFrames) }
                }
            },
        ]
        if case .region = run.target.capture { regionFrame.show(around: run.target.area) }
        // The rings are windows of their own, so a recording of a single window can't show them.
        if case .window = run.target.capture { return }
        clicks.start { [weak self] in
            guard let self else { return false }
            return phase == .recording && services.settings.highlightsClicks
        }
    }

    private func handle(_ event: DiskSpaceEvent) {
        switch event {
        case .low(let free):
            clear(.driveMissing)
            add(.lowDiskSpace(freeBytes: free))
        case .critical: stopRecording(.diskFull)
        case .recovered:
            clear(.driveMissing)
            problems.filter { $0.id == RecordingProblem.lowDiskSpace(freeBytes: 0).id }.forEach(clear)
        case .volumeMissing: add(.driveMissing)
        }
    }

    private func checkTimeLimit(at seconds: TimeInterval) {
        guard let minutes = services.settings.timeLimitMinutes else { return }
        let left = TimeInterval(minutes * 60) - seconds
        if left <= 0 {
            stopRecording(.timeLimit)
        } else if left <= 60, minutes > 1, !hasAnnouncedTimeLimit {
            hasAnnouncedTimeLimit = true
            notices.post(
                RecordingNotice(
                    id: "time limit",
                    tone: .information,
                    symbol: "timer",
                    title: "One minute left",
                    message: "The recording stops at your limit of \(minutes) minutes."
                )
            )
        }
    }

    private func add(_ problem: RecordingProblem) {
        guard isRecording, !problems.contains(problem) else { return }
        problems.removeAll { $0.id == problem.id }
        problems.append(problem)
        notices.post(problem.notice)
    }

    private func clear(_ problem: RecordingProblem) {
        guard problems.contains(where: { $0.id == problem.id }) else { return }
        problems.removeAll { $0.id == problem.id }
        notices.remove(problem.id)
    }

    /// Shows the notices of all current problems again, after the teacher closed them.
    func showProblems() { for problem in problems { notices.post(problem.notice) } }

    func refreshMicrophoneMode() {
        let current = MicrophoneMode.current
        if current != microphoneMode { microphoneMode = current }
    }

    /// Keeps the hidden windows hidden while windows open and close.
    private func followExclusions() {
        observeChanges(of: self) {
            _ = $0.services.captureExclusions.windowIDs
        } then: {
            $0.updateExclusions()
        }
    }

    /// One update at a time, always ending with the latest list.
    private func updateExclusions() {
        guard run != nil else { return }
        needsExclusionUpdate = true
        guard exclusionUpdate == nil else { return }
        exclusionUpdate = Task {
            while needsExclusionUpdate, let session = run?.session {
                needsExclusionUpdate = false
                do {
                    try await session.updateExcludedWindows(Array(services.captureExclusions.windowIDs))
                } catch {
                    log.error("Could not hide windows from the recording, code \((error as NSError).code)")
                }
            }
            exclusionUpdate = nil
        }
    }

    // MARK: Pausing, discarding

    /// ⌥⌘P.
    func togglePause() {
        guard let session = run?.session else { return }
        switch phase {
        case .recording:
            services.state.transitionRecording(to: .paused)
            Task { await session.pause() }
        case .paused:
            services.state.transitionRecording(to: .recording)
            Task { await session.resume() }
        default: break
        }
    }

    func confirmDiscard() {
        guard isRecording else { return }
        dialog.show(
            RecordingDialog(
                symbol: "trash",
                title: "Discard this recording?",
                message:
                    "The \(Self.spokenDuration(elapsedSeconds)) recorded so far will be deleted. You can’t undo this.",
                buttons: [
                    .init(title: "Discard", role: .destructive) { [weak self] in self?.discard() },
                    .init(title: "Keep Recording", role: .cancel),
                ]
            ),
            on: run?.target.display
        )
    }

    func confirmRestart() {
        guard isRecording else { return }
        dialog.show(
            RecordingDialog(
                symbol: "arrow.counterclockwise",
                title: "Start over?",
                message:
                    "The \(Self.spokenDuration(elapsedSeconds)) recorded so far will be deleted, and a new recording starts.",
                buttons: [
                    .init(title: "Start Over", role: .destructive) { [weak self] in self?.restart() },
                    .init(title: "Keep Recording", role: .cancel),
                ]
            ),
            on: run?.target.display
        )
    }

    private func restart() {
        guard isRecording else { return }
        let hadMicrophone = recordsMicrophone
        discard()
        startRecording(withoutMicrophone: !hadMicrophone)
    }

    private func discard() {
        guard isRecording, let session = run?.session else { return }
        endMonitoring()
        run = nil
        services.state.transitionRecording(to: .notRecording)
        discardTask = Task { await session.cancel() }
    }

    static func spokenDuration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    // MARK: Stopping

    func stopRecording(_ reason: StopReason = .teacher) {
        guard isRecording, let run, finishTask == nil else { return }
        services.state.transitionRecording(to: .finalizing)
        endMonitoring()
        finishTask = Task {
            let result: Result<FinishedRecording, any Error>
            do { result = .success(try await run.session.stop()) } catch { result = .failure(error) }
            self.run = nil
            finishTask = nil
            services.state.transitionRecording(to: .notRecording)
            finished(result, reason: reason, folder: run.folder)
        }
    }

    private func endMonitoring() {
        for monitor in monitors { monitor.cancel() }
        monitors = []
        clicks.stop()
        regionFrame.hide()
        dialog.close()
        notices.removeAll()
        problems = []
        meter.reset()
    }

    private func finished(_ result: Result<FinishedRecording, any Error>, reason: StopReason, folder: URL) {
        switch result {
        case .success(let recording):
            lastRecording = recording
            // When quitting, the library finds the file at the next launch.
            guard reason != .quitting else { return }
            services.library.recordingFinished(at: recording.url)
            if let notice = Self.notice(for: reason) { notices.post(notice) }
        case .failure(RecordingError.nothingRecorded):
            notices.post(
                RecordingNotice(
                    id: "finished",
                    tone: .information,
                    symbol: "film",
                    title: "Nothing was recorded",
                    message: "The recording was stopped before the first picture."
                )
            )
        case .failure(let error):
            log.error("Recording could not be finished, code \((error as NSError).code)")
            guard reason != .quitting else { return }
            recoveryTask = Task { await offerRecovery(in: folder, after: error) }
        }
    }

    private static func notice(for reason: StopReason) -> RecordingNotice? {
        func make(_ tone: RecordingNotice.Tone, _ symbol: String, _ title: String, _ message: String) -> RecordingNotice
        {
            RecordingNotice(id: "finished", tone: tone, symbol: symbol, title: title, message: message)
        }
        return switch reason {
        // The teacher pressed stop in the macOS menu bar.
        case .teacher, .quitting, .ended(.captureStoppedByUser): nil
        case .timeLimit:
            make(.success, "timer", "Time limit reached", "The recording was stopped and saved.")
        case .diskFull:
            make(
                .warning,
                "internaldrive",
                "The disk is almost full",
                "The recording was stopped and saved. Free some space before the next one."
            )
        case .ended(.captureStopped), .ended(.targetUnavailable):
            make(
                .warning,
                "display.trianglebadge.exclamationmark",
                "The recording ended early",
                "The screen or window went away. Everything up to then was saved."
            )
        case .ended:
            make(
                .warning,
                "exclamationmark.triangle",
                "The recording ended early",
                "Something went wrong. Everything up to then was saved."
            )
        }
    }

    // MARK: Recovery

    private static func isAnotherCopyRunning(_ configuration: LaunchConfiguration) -> Bool {
        guard configuration.sandboxFolder == nil, let id = Bundle.main.bundleIdentifier else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id).contains { $0 != .current }
    }

    /// Offers recordings that a crash or a full disk cut short. Files being written now are never among them.
    func offerRecovery(in folder: URL? = nil, after error: (any Error)? = nil) async {
        let folder = folder ?? self.folder
        let found = await RecordingRecovery.interruptedRecordings(in: folder)
        guard let newest = found.first else {
            if let error {
                dialog.show(
                    RecordingDialog(
                        symbol: "exclamationmark.triangle",
                        title: "The recording could not be saved",
                        message: error.localizedDescription,
                        buttons: [.init(title: "OK", role: .preferred)]
                    ),
                    on: nil
                )
            }
            return
        }
        // A recording may have been started while the files were examined.
        guard phase == .notRecording else { return }
        let total = Self.spokenDuration(Int(found.map(\.duration).reduce(0, +).rounded()))
        let when = newest.startedAt.formatted(date: .abbreviated, time: .shortened)
        dialog.show(
            RecordingDialog(
                symbol: "film.stack",
                title: found.count == 1 ? "A recording was interrupted" : "\(found.count) recordings were interrupted",
                message: found.count == 1
                    ? "Recover it? It is from \(when), and \(total) can be saved."
                    : "Recover them? The newest is from \(when), and \(total) can be saved in all.",
                buttons: [
                    .init(title: "Delete…", role: .destructive) { [weak self] in self?.confirmDelete(found) },
                    .init(title: "Not Now", role: .cancel),
                    .init(title: "Recover", role: .preferred) { [weak self] in self?.recover(found, into: folder) },
                ]
            ),
            on: nil
        )
    }

    private func confirmDelete(_ recordings: [InterruptedRecording]) {
        dialog.show(
            RecordingDialog(
                symbol: "trash",
                title: recordings.count == 1
                    ? "Delete the interrupted recording?" : "Delete the interrupted recordings?",
                message: "You can’t undo this.",
                buttons: [
                    .init(title: "Delete", role: .destructive) {
                        for recording in recordings { try? RecordingRecovery.discard(recording) }
                    },
                    .init(title: "Cancel", role: .cancel),
                ]
            ),
            on: nil
        )
    }

    private func recover(_ recordings: [InterruptedRecording], into folder: URL) {
        recoveryTask = Task {
            var recovered: [URL] = []
            for recording in recordings {
                do {
                    recovered.append(try await RecordingRecovery.recover(recording, into: folder).url)
                } catch {
                    log.error("Recovery failed, code \((error as NSError).code)")
                }
            }
            // Newest first. The library finds any others by itself, and one review window is enough.
            if let url = recovered.first { services.library.recordingFinished(at: url) }
            let failed = recordings.count - recovered.count
            if failed > 0 {
                notices.post(
                    RecordingNotice(
                        id: "recovery",
                        tone: .warning,
                        symbol: "exclamationmark.triangle",
                        title: failed == 1
                            ? "A recording could not be recovered" : "\(failed) recordings could not be recovered",
                        message: "Chalkcast offers it again the next time you open it."
                    )
                )
            }
        }
    }

    /// Waits for a running recovery, for the self-test.
    func recoveryFinished() async { await recoveryTask?.value }

    // MARK: Screenshots

    /// Saves a picture of what a recording would show, and puts it on the clipboard.
    func takeScreenshot() {
        Task { await captureScreenshot() }
    }

    @discardableResult
    func captureScreenshot() async -> URL? {
        services.permissions.refresh()
        guard services.permissions.status(for: .screenRecording) == .granted else {
            showFixIt(
                [.screenRecording],
                goal: "Take Screenshot",
                check: { [weak self] in
                    guard let permissions = self?.services.permissions else { return [] }
                    permissions.refresh()
                    return permissions.status(for: .screenRecording) == .granted ? [] : [.screenRecording]
                },
                proceed: { [weak self] _ in self?.takeScreenshot() }
            )
            return nil
        }
        do {
            let target: ResolvedTarget
            if let run {
                target = run.target
            } else {
                switch try await targets.resolve() {
                case .ready(let resolved): target = resolved
                case .needsChoice(let reason):
                    picker.show(reason: reason)
                    return nil
                }
            }
            let image = try await environment.takePicture(target.capture, Array(services.captureExclusions.windowIDs))
            let folder = folder.appending(path: "Screenshots", directoryHint: .isDirectory)
            let url = try await Task.detached { try Screenshotter.save(image, to: folder) }.value
            try Screenshotter.copy(image, to: environment.pasteboard)
            notices.area = target.display.visibleFrame
            notices.post(
                RecordingNotice(
                    id: "screenshot",
                    tone: .success,
                    symbol: "camera.viewfinder",
                    title: "Screenshot saved",
                    message: "It is also on the clipboard, ready to paste.",
                    actionTitle: "Show in Finder",
                    action: { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                )
            )
            return url
        } catch {
            notices.post(
                RecordingNotice(
                    id: "screenshot",
                    tone: .warning,
                    symbol: "exclamationmark.triangle",
                    title: "The screenshot could not be taken",
                    message: error.localizedDescription
                )
            )
            return nil
        }
    }
}
