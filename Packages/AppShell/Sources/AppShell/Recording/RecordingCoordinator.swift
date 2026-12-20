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
    /// The services own this object, but a recording that is being saved can keep it alive a little longer than them. So
    /// it has a share in what it needs at any time, and reaches the other features only while they exist.
    @ObservationIgnored private(set) weak var services: AppServices?
    @ObservationIgnored private let state: AppState
    @ObservationIgnored let settings: SettingsStore
    @ObservationIgnored private let permissions: PermissionsManager
    @ObservationIgnored private let configuration: LaunchConfiguration
    @ObservationIgnored let recordedWindows: RecordedWindows
    /// Takes every new file.
    @ObservationIgnored var openForReview: @MainActor (URL) -> Void

    // MARK: Work in progress

    @ObservationIgnored private var run: Run?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Why the capture ended while the countdown was running.
    @ObservationIgnored private var startFailure: RecordingError?
    @ObservationIgnored private var finishTask: Task<Void, Never>?
    @ObservationIgnored private var discardTask: Task<Void, Never>?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var monitors: [Task<Void, Never>] = []
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var windowUpdate: Task<Void, Never>?
    @ObservationIgnored private var needsWindowUpdate = false
    /// What the capture was last told successfully.
    @ObservationIgnored private var shownWindowIDs: Set<CGWindowID> = []
    @ObservationIgnored private var hasOutdatedWindows = false
    /// From the moment the app wants to quit, unless another feature refuses.
    @ObservationIgnored private var isQuitting = false
    /// What is left to do if the app keeps running after all.
    @ObservationIgnored private var postponed: [@MainActor () -> Void] = []
    @ObservationIgnored private var hasAnnouncedTimeLimit = false
    /// Quits, and opens the app again if told so. Tests replace it.
    @ObservationIgnored var quit: @MainActor (Bool) -> Void
    /// The teacher chose "Stop and Save" when asked about quitting.
    @ObservationIgnored private var mayStopToQuit = false
    /// What viewers see, from the start of a recording to its end. Nil for a recording of the camera.
    private(set) var recordedArea: RecordedArea?
    /// The recorded window is minimized or on another desktop.
    @ObservationIgnored private var isWindowHidden = false
    /// False when the picture can't be turned to where the window is.
    @ObservationIgnored private var isWindowFollowed = true
    /// Where the recorded window was reported last.
    @ObservationIgnored private var windowPlace: WindowPlace?
    /// What the running recording uses.
    @ObservationIgnored private var usedMicrophone = MicrophoneChoice.none
    @ObservationIgnored private var microphoneChange: Task<Void, Never>?
    /// Whether the camera bubble has room in it.
    private var bubbleFits = true
    /// Where the last recording went, for the self-test.
    @ObservationIgnored private(set) var lastRecording: FinishedRecording?

    init(services: AppServices, environment: RecordingEnvironment? = nil) {
        let environment = environment ?? .standard(for: services.configuration)
        let orderFront = environment.orderFront
        self.services = services
        state = services.state
        settings = services.settings
        permissions = services.permissions
        configuration = services.configuration
        recordedWindows = services.recordedWindows
        openForReview = { [weak services] in services?.library.recordingFinished(at: $0) }
        quit = { [weak services] in services?.quit(reopening: $0) }
        self.environment = environment
        targets = RecordingTargets(
            settings: services.settings,
            catalog: environment.catalog,
            displays: environment.displays
        )
        countdown = Countdown(beat: environment.countdownBeat, orderFront: orderFront)
        notices = RecordingNotices(displays: environment.displays, orderFront: orderFront)
        dialog = RecordingDialogPresenter(orderFront: orderFront)
        fixIt = FixItWindow(orderFront: orderFront)
        regionSelector = RegionSelector(orderFront: orderFront)
        clicks = ClickHighlighter(recordedWindows: services.recordedWindows, orderFront: orderFront)
        regionFrame = RegionFrame(orderFront: orderFront)
    }

    private var camera: CameraCoordinator? { services.map(environment.camera) }

    var phase: RecordingPhase { state.recordingPhase }
    var isRecording: Bool { phase == .recording || phase == .paused }

    /// Where recordings are saved.
    var folder: URL { configuration.libraryFolder ?? settings.libraryFolder }

    // MARK: Feature

    func start() {
        services?.hotkeys.setHandler(for: .toggleRecording) { [weak self] in self?.toggle() }
        services?.hotkeys.setHandler(for: .togglePause) { [weak self] in self?.togglePause() }
        followRecordedWindows()
        followMicrophoneSetting()
        followBubble()
        observeChanges(of: self) {
            _ = $0.camera?.status
        } then: {
            $0.cameraChanged()
        }
        tasks = [
            Task { [weak self, list = environment.microphones] in
                self?.microphones = await Task.detached { list() }.value
                guard self?.configuration.usesRealCameraAndMicrophone == true else { return }
                for await devices in MicrophoneDevices.changes() {
                    self?.microphones = devices.map { Microphone(id: $0.id, name: $0.name) }
                }
            },
            Task { [weak self] in
                let changes = NotificationCenter.default.notifications(
                    named: NSApplication.didChangeScreenParametersNotification
                )
                for await _ in changes.map({ _ in () }) { self?.displaysChanged() }
            },
        ]
        // Another copy of the app may be writing to the same folder at this moment.
        if configuration.selfTestFolder == nil, !Self.isAnotherCopyRunning(configuration) {
            tasks.append(
                Task { [weak self, folder] in
                    await RecordingRecovery.removeLeftovers(in: folder)
                    await self?.offerRecovery()
                }
            )
        }
    }

    /// Displays were connected, disconnected or rearranged.
    func displaysChanged() {
        targets.refreshDisplays()
        followDisplays()
        notices.update()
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

    /// Asks first while recording. "Stop and Save" quits again. Nothing waits for the answer.
    func mayQuit() -> Bool {
        guard isRecording, !mayStopToQuit else { return true }
        let reopens = services?.quitController.reopens ?? false
        dialog.show(
            RecordingDialog(
                symbol: "record.circle",
                title: "You are still recording",
                message: "Chalkcast can save the \(Self.spokenDuration(elapsedSeconds)) recorded so far and then quit.",
                buttons: [
                    .init(title: "Keep Recording", role: .cancel),
                    .init(title: "Stop and Save", role: .preferred) { [weak self] in
                        self?.mayStopToQuit = true
                        self?.quit(reopens)
                    },
                ]
            ),
            on: currentDisplay
        )
        return false
    }

    /// Saves a running recording. Never refuses: what can't be saved now is offered for recovery at the next launch.
    func prepareToQuit() async -> Bool {
        isQuitting = true
        regionSelector.cancel()
        startTask?.cancel()
        await startTask?.value
        stopRecording()
        await finishTask?.value
        await discardTask?.value
        await recoveryTask?.value
        return true
    }

    func quitWasRefused() {
        isQuitting = false
        mayStopToQuit = false
        let actions = postponed
        postponed = []
        for action in actions { action() }
    }

    /// When quitting, no window opens any more; the library finds new files at the next launch.
    private func unlessQuitting(_ action: @escaping @MainActor () -> Void) {
        if isQuitting { postponed.append(action) } else { action() }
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
        guard !isQuitting, startTask == nil, finishTask == nil, state.transitionRecording(to: .preparing) else {
            return
        }
        regionSelector.cancel()
        picker.close()
        fixIt.close()
        dialog.close()
        notices.removeAll()
        problems = []
        startFailure = nil
        // Turned off only to show the last recording.
        camera?.comeBack()
        startTask = Task {
            _ = try? await unlessCancelled { await self.discardTask?.value }
            let next = await attempt(withoutMicrophone: withoutMicrophone)
            startTask = nil
            // Only now is the flow ready for another attempt.
            next?()
        }
    }

    func cancelStart() { startTask?.cancel() }

    /// Returns what to show when the recording did not start.
    private func attempt(withoutMicrophone: Bool) async -> (@MainActor () -> Void)? {
        let wantsMicrophone = settings.recordsMicrophone && !withoutMicrophone && environment.allowsMicrophone
        let target: ResolvedTarget
        do {
            let found = try await unlessCancelled { await self.preflight(wantsMicrophone: wantsMicrophone) }
            guard found.isEmpty else {
                return abandon { self.showFixIt(found, wantsMicrophone: wantsMicrophone) }
            }
            switch try await unlessCancelled({ try await self.targets.resolve() }) {
            case .ready(let resolved): target = resolved
            case .needsChoice(let reason): return abandon { self.picker.show(reason: reason) }
            }
        } catch is CancellationError {
            return abandon()
        } catch {
            return abandon { self.showStartError(error) }
        }

        let source: any CaptureSource
        if target.capture == .camera {
            guard let camera else { return abandon() }
            source = CameraCaptureSource(camera: camera, microphone: environment.makeMicrophone())
        } else {
            source = environment.makeSource()
        }
        notices.displayUUID = target.display.uuid
        setRecordedArea(RecordedArea(target))
        let folder = folder
        shownWindowIDs = recordedWindows.windowIDs
        hasOutdatedWindows = false
        let session = RecordingSession(
            configuration: RecordingConfiguration(
                target: target.capture,
                preset: settings.value(\.qualityPreset, default: QualityPreset.standard),
                codec: settings.value(\.videoCodec, default: VideoCodec.hevc),
                capturesMicrophone: wantsMicrophone,
                microphoneID: settings.microphoneID,
                // Without the screen, the sound of the Mac is only a disturbance.
                capturesSystemAudio: settings.recordsSystemAudio && target.capture != .camera,
                showsCursor: settings.showsCursor,
                visibleWindowIDs: Array(shownWindowIDs),
                outputFolder: folder
            ),
            source: source
        )
        let run = Run(session: session, target: target, folder: folder)
        self.run = run
        recordsMicrophone = wantsMicrophone
        usedMicrophone = settings.microphoneChoice
        elapsedSeconds = 0
        hasAnnouncedTimeLimit = false
        meter.reset()
        listen(to: run)

        do {
            try await unlessCancelled { try await session.prepare() }
            // Windows may have opened since the list above was made.
            updateRecordedWindows()
            try checkStart()
            let seconds = settings.countdown.rawValue
            if seconds > 0 {
                state.transitionRecording(to: .countdown)
                showRegionFrame()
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
            setRecordedArea(nil)
            // In the background: a capture that hangs while starting would hold up the next start. The session stops it
            // whenever it answers.
            discardTask = Task { await session.cancel() }
            return failure is CancellationError ? abandon() : abandon { self.showStartError(failure) }
        }
        state.transitionRecording(to: .recording)
        monitor(run)
        return nil
    }

    private func checkStart() throws {
        if let startFailure { throw startFailure }
        try Task.checkCancellation()
    }

    private func abandon(then next: (@MainActor () -> Void)? = nil) -> (@MainActor () -> Void)? {
        state.transitionRecording(to: .notRecording)
        return next
    }

    private func preflight(wantsMicrophone: Bool) async -> [PreflightProblem] {
        let list = environment.microphones
        // A chosen microphone that is gone is replaced by the default one, so any will do.
        let hasMicrophone = wantsMicrophone ? await Task.detached { !list().isEmpty }.value : true
        return await Preflight.problems(
            permissions: permissions,
            picture: await neededPicture(),
            folder: folder,
            wantsMicrophone: wantsMicrophone,
            hasMicrophone: hasMicrophone,
            freeBytes: environment.freeBytes
        )
    }

    private func neededPicture() async -> Preflight.Picture {
        guard targets.choice == .camera, let camera else { return .screen }
        permissions.refresh()
        return .camera(isAllowed: !camera.needsAccess, isConnected: await camera.hasCamera())
    }

    private func showStartError(_ error: any Error) {
        switch error as? RecordingError {
        case .screenRecordingNotPermitted:
            showFixIt([.screenRecording], wantsMicrophone: settings.recordsMicrophone, isScreenRefused: true)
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

    /// `isScreenRefused`: macOS refused the capture although it calls the permission granted, which happens until the app
    /// is opened again. So the status can't tell when this is fixed, and the problem stays listed.
    private func showFixIt(_ problems: [PreflightProblem], wantsMicrophone: Bool, isScreenRefused: Bool = false) {
        showFixIt(
            problems,
            goal: "Start Recording",
            isScreenRefused: isScreenRefused,
            check: { [weak self] in
                let found = await self?.preflight(wantsMicrophone: wantsMicrophone) ?? []
                return isScreenRefused && !found.contains(.screenRecording) ? [.screenRecording] + found : found
            },
            proceed: { [weak self] in self?.startRecording(withoutMicrophone: $0) }
        )
    }

    private func showFixIt(
        _ problems: [PreflightProblem],
        goal: String,
        isScreenRefused: Bool = false,
        check: @escaping () async -> [PreflightProblem],
        proceed: @escaping (Bool) -> Void
    ) {
        services?.annotation.uncoverWindows()
        let permissions = permissions
        fixIt.show(
            problems,
            goal: goal,
            actions: FixItWindow.Actions(
                check: check,
                request: { [weak self] permission in
                    // Asking for what is granted would do nothing.
                    if isScreenRefused, permission == .screenRecording {
                        return permissions.openSystemSettings(for: permission)
                    }
                    Task { await self?.services?.onboarding.ask(for: permission) }
                },
                openSettings: { permissions.openSystemSettings(for: $0) },
                quitAndReopen: { [weak self] in self?.services?.onboarding.quitAndReopen() },
                chooseFolder: configuration.libraryFolder == nil
                    ? { [weak self] in self?.chooseFolder() } : nil,
                proceed: { [weak self] in
                    self?.fixIt.close()
                    proceed($0)
                }
            )
        )
    }

    func chooseFolder() {
        guard let services else { return }
        NSApp.activate()
        LibraryFolderPanel.show(services, on: fixIt.panel) { _ in }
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
        case .window(let place): windowMoved(to: place)
        case .warning(.microphoneSilent): add(.microphoneSilent)
        case .warning(.microphoneSignalReturned): clear(.microphoneSilent)
        case .warning(.windowNotFollowed):
            isWindowFollowed = false
            add(.windowNotFollowed)
        case .warning(.windowFollowed):
            isWindowFollowed = true
            clear(.windowNotFollowed)
        case .warning(.microphoneLost(let switched)):
            clear(.microphoneLost(switchedToDefault: !switched))
            add(.microphoneLost(switchedToDefault: switched))
        case .finishing(let error), .stopped(let error):
            switch phase {
            case .recording, .paused: stopRecording(error.map { .ended($0) } ?? .teacher)
            case .preparing, .countdown:
                startFailure = error
                startTask?.cancel()
            // The end of the video is fixed now, so what was drawn may go.
            case .finalizing: services?.annotation.putAway()
            case .notRecording: break
            }
        }
    }

    private func monitor(_ run: Run) {
        if isWindowHidden { add(.windowHidden) }
        if !isWindowFollowed { add(.windowNotFollowed) }
        changeMicrophone()
        let disk = DiskSpaceMonitor(freeBytes: environment.freeBytes)
        let interval = environment.diskCheckInterval
        // Found out during the countdown.
        if hasOutdatedWindows { reportMissingWindows() }
        cameraChanged()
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
                    if Self.isStuttering(from: last, to: current) {
                        add(.droppingFrames)
                    } else {
                        clear(.droppingFrames)
                    }
                    last = current
                    if hasOutdatedWindows { updateRecordedWindows() }
                }
            },
        ]
        showRegionFrame()
        // There is nothing on the screen that viewers see.
        guard run.target.capture != .camera else { return }
        clicks.start { [weak self] in
            guard let self else { return false }
            return phase == .recording && settings.highlightsClicks
        }
    }

    /// Viewers notice when one frame in twenty is missing, but not a few single ones. On a still screen nearly all frames
    /// are repeated ones.
    static func isStuttering(from earlier: RecordingStatistics, to later: RecordingStatistics) -> Bool {
        let dropped = later.framesDropped - earlier.framesDropped
        let shown =
            later.framesWritten + later.framesRepeated - earlier.framesWritten - earlier.framesRepeated
        return dropped >= 5 && dropped * 19 > shown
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

    func checkTimeLimit(at seconds: TimeInterval) {
        guard let minutes = settings.timeLimitMinutes else { return }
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

    /// A camera that comes back continues by itself. One that fails ends the recording, through its `CameraCaptureSource`.
    private func cameraChanged() {
        guard run?.target.capture == .camera, let camera else { return }
        switch camera.status {
        case .disconnected, .noCamera, .off: add(.cameraLost)
        case .running: clear(.cameraLost)
        case .starting, .failed: break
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

    /// Windows that viewers should see can open while recording, such as the camera bubble.
    private func followRecordedWindows() {
        observeChanges(of: self) {
            _ = $0.recordedWindows.windowIDs
        } then: {
            $0.updateRecordedWindows()
        }
    }

    /// One update at a time, always ending with the latest list.
    private func updateRecordedWindows() {
        guard run != nil else { return }
        needsWindowUpdate = true
        guard windowUpdate == nil else { return }
        windowUpdate = Task {
            var failures = 0
            while needsWindowUpdate, let run {
                needsWindowUpdate = false
                let ids = recordedWindows.windowIDs
                do {
                    try await run.session.updateVisibleWindows(Array(ids))
                    guard self.run?.id == run.id else { continue }
                    failures = 0
                    shownWindowIDs = ids
                    hasOutdatedWindows = false
                    clear(.windowMissing)
                } catch {
                    log.error("Could not change the recorded windows, code \((error as NSError).code)")
                    guard self.run?.id == run.id else { continue }
                    failures += 1
                    if failures < 4 {
                        try? await Task.sleep(for: environment.windowRetryDelay * failures)
                        needsWindowUpdate = true
                    } else {
                        // The monitor tries again every few seconds.
                        hasOutdatedWindows = true
                        reportMissingWindows()
                    }
                }
            }
            windowUpdate = nil
        }
    }

    /// Windows that only closed are not missed by anybody.
    private func reportMissingWindows() {
        if !recordedWindows.windowIDs.isSubset(of: shownWindowIDs) { add(.windowMissing) }
    }

    // MARK: What viewers see

    /// Brings bubble and whiteboard into the video, and lets them go back for nil.
    private func setRecordedArea(_ area: RecordedArea?) {
        if area == nil {
            isWindowHidden = false
            isWindowFollowed = true
            windowPlace = nil
        }
        guard area != recordedArea else { return }
        recordedArea = area
        services?.annotation.setRecordedArea(area)
        bubbleFits = camera?.bubble.stay(in: area) ?? true
        if area != nil, regionFrame.panel.isVisible || isRecording { showRegionFrame() }
    }

    /// Around a window, too, since only what is drawn on it is in the video.
    private func showRegionFrame() {
        if let recordedArea, !recordedArea.isWholeDisplay, !isWindowHidden {
            regionFrame.show(around: recordedArea.frame)
        } else {
            regionFrame.hide()
        }
    }

    /// What is recorded has other coordinates when another display is the main one, or its own resolution changed.
    private func followDisplays() {
        guard let run, recordedArea != nil else { return }
        if case .window = run.target.capture {
            // It may have been reported before the displays were known.
            if let windowPlace { windowMoved(to: windowPlace) }
        } else if let target = targets.current(run.target) {
            setRecordedArea(RecordedArea(target))
        }
    }

    private func windowMoved(to place: WindowPlace) {
        guard let run, case .window(let id) = run.target.capture else { return }
        windowPlace = place
        isWindowHidden = !place.isVisible
        guard place.isVisible else {
            regionFrame.hide()
            return add(.windowHidden)
        }
        clear(.windowHidden)
        let window = RecordableWindow(
            id: id,
            title: "",
            applicationName: "",
            bundleIdentifier: "",
            frame: place.frame
        )
        guard let target = targets.target(for: window) else { return }
        setRecordedArea(RecordedArea(target))
        if isRecording { showRegionFrame() }
        if notices.displayUUID != target.display.uuid {
            notices.displayUUID = target.display.uuid
            notices.update()
        }
    }

    /// Tells the teacher when the camera is on but can't be in the video.
    private func followBubble() {
        observeChanges(of: self) {
            _ = ($0.phase, $0.bubbleFits, $0.camera?.isOn)
        } then: {
            if !$0.bubbleFits, $0.camera?.isOn == true {
                $0.add(.cameraNotInVideo)
            } else {
                $0.clear(.cameraNotInVideo)
            }
        }
    }

    // MARK: Microphone

    private func followMicrophoneSetting() {
        observeChanges(of: self) {
            _ = $0.settings.microphoneChoice
        } then: {
            $0.changeMicrophone()
        }
    }

    /// Switches a running recording to the microphone in the settings. One change at a time, ending with the latest. A
    /// recording that began without a microphone stays without.
    private func changeMicrophone() {
        guard isRecording, recordsMicrophone, microphoneChange == nil else { return }
        microphoneChange = Task {
            while let session = run?.session, isRecording, usedMicrophone != settings.microphoneChoice {
                let choice = settings.microphoneChoice
                usedMicrophone = choice
                await session.setMicrophoneMuted(choice == .none)
                guard choice != .none else { continue }
                do {
                    try await session.useMicrophone(settings.microphoneID)
                    clear(.microphoneLost(switchedToDefault: true))
                    clear(.microphoneNotChanged)
                } catch {
                    log.error("Could not change the microphone, code \((error as NSError).code)")
                    add(.microphoneNotChanged)
                }
            }
            microphoneChange = nil
        }
    }

    // MARK: Pausing, discarding

    /// ⌥⌘P.
    func togglePause() {
        guard let session = run?.session else { return }
        switch phase {
        case .recording:
            state.transitionRecording(to: .paused)
            Task { await session.pause() }
        case .paused:
            state.transitionRecording(to: .recording)
            Task { await session.resume() }
        default: break
        }
    }

    /// The display being recorded, as it is now; nil when it is gone.
    private var currentDisplay: RecordableDisplay? {
        let uuid = recordedArea?.displayUUID ?? run?.target.display.uuid
        return targets.displays.first { $0.uuid == uuid }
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
            on: currentDisplay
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
            on: currentDisplay
        )
    }

    private func restart() {
        guard isRecording else { return }
        let hadMicrophone = recordsMicrophone
        discard(keepsDrawings: true)
        startRecording(withoutMicrophone: !hadMicrophone)
    }

    private func discard(keepsDrawings: Bool = false) {
        guard isRecording, let session = run?.session else { return }
        endMonitoring()
        if !keepsDrawings { services?.annotation.putAway() }
        setRecordedArea(nil)
        run = nil
        state.transitionRecording(to: .notRecording)
        discardTask = Task { await session.cancel() }
    }

    static func spokenDuration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }

    // MARK: Stopping

    func stopRecording(_ reason: StopReason = .teacher) {
        guard isRecording, let run, finishTask == nil else { return }
        state.transitionRecording(to: .finalizing)
        endMonitoring()
        finishTask = Task {
            let result: Result<FinishedRecording, any Error>
            do { result = .success(try await run.session.stop()) } catch { result = .failure(error) }
            self.run = nil
            finishTask = nil
            services?.annotation.putAway()
            setRecordedArea(nil)
            state.transitionRecording(to: .notRecording)
            if case .success(let recording) = result { lastRecording = recording }
            unlessQuitting { self.finished(result, reason: reason, run: run) }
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

    private func finished(_ result: Result<FinishedRecording, any Error>, reason: StopReason, run: Run) {
        switch result {
        case .success(let recording):
            openForReview(recording.url)
            let isCopied =
                settings.copiesNewRecordings
                && (services?.library.copiedFile ?? CopiedFile()).copy(recording.url, to: environment.pasteboard)
            let isDisplayGone =
                run.target.capture != .camera
                && !environment.displays().contains { $0.uuid == run.target.display.uuid }
            if var notice = Self.notice(for: reason, isDisplayGone: isDisplayGone) {
                if isCopied { notice.message += " It is also on the clipboard, ready to paste." }
                notices.post(notice)
            } else if isCopied {
                notices.post(
                    RecordingNotice(
                        id: "finished",
                        tone: .success,
                        symbol: "doc.on.clipboard",
                        title: "Recording copied",
                        message: "It is on the clipboard, ready to paste in a chat, an email or a folder."
                    )
                )
            }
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
            recoveryTask = Task { await offerRecovery(in: run.folder, after: error) }
        }
    }

    static func notice(for reason: StopReason, isDisplayGone: Bool) -> RecordingNotice? {
        func make(_ tone: RecordingNotice.Tone, _ symbol: String, _ title: String, _ message: String) -> RecordingNotice
        {
            RecordingNotice(id: "finished", tone: tone, symbol: symbol, title: title, message: message)
        }
        return switch reason {
        // The teacher pressed stop in the macOS menu bar.
        case .teacher, .ended(.captureStoppedByUser): nil
        case .timeLimit:
            make(.success, "timer", "Time limit reached", "The recording was stopped and saved.")
        case .diskFull:
            make(
                .warning,
                "internaldrive",
                "The disk is almost full",
                "The recording was stopped and saved. Free some space before the next one."
            )
        case .ended(.cameraUnavailable):
            make(
                .warning,
                "video.slash",
                "The recording ended early",
                "The camera stopped working. Everything up to then was saved."
            )
        case .ended(let error) where isDisplayGone || error == .targetUnavailable:
            make(
                .warning,
                "display.trianglebadge.exclamationmark",
                "The recording ended early",
                "The screen or window went away. Everything up to then was saved."
            )
        case .ended(.captureStopped):
            make(
                .warning,
                "exclamationmark.triangle",
                "The recording ended early",
                "macOS stopped recording the screen. Everything up to then was saved."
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
        guard phase == .notRecording else {
            // The next recording was started while the files were examined. A question would disturb it.
            if let error {
                notices.post(
                    RecordingNotice(
                        id: "not saved",
                        tone: .warning,
                        symbol: "exclamationmark.triangle",
                        title: "Your last recording could not be saved",
                        message: found.isEmpty
                            ? error.localizedDescription
                            : "Chalkcast kept what it could and offers to recover it the next time you open it."
                    )
                )
            }
            return
        }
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
            if let url = recovered.first { unlessQuitting { self.openForReview(url) } }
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
        permissions.refresh()
        guard permissions.status(for: .screenRecording) == .granted else {
            showFixIt(
                [.screenRecording],
                goal: "Take Screenshot",
                check: { [weak self] in
                    guard let permissions = self?.permissions else { return [] }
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
            // The camera has no screenshots. Whoever asks for one wants the screen.
            let capture = target.capture == .camera ? .display(target.display.id) : target.capture
            let image = try await environment.takePicture(capture, Array(recordedWindows.windowIDs))
            environment.playShutter()
            let folder = folder.appending(path: "Screenshots", directoryHint: .isDirectory)
            let url = try await Task.detached { try Screenshotter.save(image, to: folder) }.value
            try Screenshotter.copy(image, to: environment.pasteboard)
            notices.displayUUID = target.display.uuid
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

/// What `work` returns, or `CancellationError` as soon as the current task is cancelled. Some work, such as a capture
/// that macOS does not start, takes no notice of that; it then goes on by itself.
@MainActor
func unlessCancelled<Result: Sendable>(
    _ work: @escaping @MainActor () async throws -> Result
) async throws -> Result {
    let (results, sink) = AsyncThrowingStream<Result, any Error>.makeStream()
    Task {
        do {
            sink.yield(try await work())
            sink.finish()
        } catch {
            sink.finish(throwing: error)
        }
    }
    for try await result in results {
        try Task.checkCancellation()
        return result
    }
    throw CancellationError()
}
