import AVFoundation
import AppKit
import CaptureKit
import PlatformKit
import Synchronization
import Testing

@testable import AppShell

/// The flow with generated picture and sound, in a temporary folder and without showing windows.
@MainActor
@Suite(.serialized) struct RecordingFlowTests {
    @MainActor
    private final class Setup {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        let services: AppServices
        let recording: RecordingCoordinator
        private(set) var sources: [SyntheticCaptureSource] = []
        /// Used instead of a generated source.
        var source: (any CaptureSource)?
        var displays = [display("main", x: 0)]
        var script = SyntheticCaptureSource.Script()
        private(set) var shutters = 0

        init(allowed: Bool = true) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if allowed { provider.authorizations = [.screenRecording: .granted, .microphone: .granted] }
            services = AppServices(
                configuration: try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path]),
                permissionProvider: provider
            )
            services.settings.countdown = .off
            services.settings.qualityPreset = "small"
            var environment = RecordingEnvironment.standard(for: services.configuration)
            environment.orderFront = { _ in }
            environment.countdownBeat = .milliseconds(60)
            environment.diskCheckInterval = .milliseconds(50)
            environment.windowRetryDelay = .milliseconds(10)
            weak var setup: Setup?
            environment.displays = { setup?.displays ?? [Self.display("main", x: 0)] }
            environment.makeSource = {
                if let source = setup?.source { return source }
                let source = SyntheticCaptureSource(script: setup?.script ?? .init())
                setup?.sources.append(source)
                return source
            }
            let space = Space()
            environment.freeBytes = { _ in space.free.withLock { $0 } }
            environment.playShutter = { setup?.shutters += 1 }
            self.space = space
            recording = RecordingCoordinator(services: services, environment: environment)
            // The review window must not open here.
            recording.openForReview = { _ in }
            setup = self
            script.screenSize = CGSize(width: 320, height: 180)
        }

        static func display(_ name: String, x: CGFloat) -> RecordableDisplay {
            RecordableDisplay(
                id: name == "main" ? 1 : 2,
                uuid: name,
                name: name,
                frame: CGRect(x: x, y: 0, width: 1440, height: 900),
                visibleFrame: CGRect(x: x, y: 0, width: 1440, height: 870)
            )
        }

        final class Space: Sendable { let free = Mutex<Int64>(50_000_000_000) }
        let space: Space

        isolated deinit {
            recording.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        var library: URL { recording.folder }

        func movies() throws -> [String] {
            // Made by the first recording.
            guard FileManager.default.fileExists(atPath: library.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(atPath: library.path).filter { $0.hasSuffix(".mp4") }
        }

        func wait(for phase: RecordingPhase) async {
            await wait { self.recording.phase == phase }
            #expect(recording.phase == phase)
        }

        func wait(atMost limit: Duration = .seconds(20), until condition: () -> Bool) async {
            let deadline = ContinuousClock.now + limit
            while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        }

        func record(for duration: Duration = .milliseconds(600)) async {
            recording.toggle()
            await wait(for: .recording)
            try? await Task.sleep(for: duration)
        }
    }

    @Test func shortcutStartsAndStopsAndLeavesAPlayableFile() async throws {
        let setup = try Setup()
        await setup.record()
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        let file = try #require(setup.recording.lastRecording)
        #expect(file.url.deletingLastPathComponent().path == setup.library.path)
        let asset = AVURLAsset(url: file.url)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        #expect(try await asset.load(.duration).seconds > 0.4)
    }

    @Test func pausedTimeIsNotInTheFile() async throws {
        let setup = try Setup()
        await setup.record(for: .milliseconds(500))
        setup.recording.togglePause()
        #expect(setup.recording.phase == .paused)
        try await Task.sleep(for: .seconds(1.5))
        setup.recording.togglePause()
        #expect(setup.recording.phase == .recording)
        try await Task.sleep(for: .milliseconds(500))
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        let duration = try #require(setup.recording.lastRecording?.duration)
        #expect(duration > 0.8 && duration < 1.8)
    }

    @Test func countdownRunsBeforeRecordingAndCanBeCancelled() async throws {
        let setup = try Setup()
        setup.services.settings.countdown = .three
        setup.recording.toggle()
        await setup.wait(for: .countdown)
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().isEmpty)
        #expect(!setup.recording.countdown.isRunning)

        setup.recording.toggle()
        await setup.wait(for: .countdown)
        await setup.wait(for: .recording)
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
    }

    @Test func skippingTheCountdownStartsAtOnce() async throws {
        let setup = try Setup()
        setup.services.settings.countdown = .five
        var environment = setup.recording.environment
        environment.countdownBeat = .seconds(60)
        let recording = RecordingCoordinator(services: setup.services, environment: environment)
        recording.toggle()
        await setup.wait { recording.countdown.isRunning }
        recording.countdown.skip()
        await setup.wait { recording.phase == .recording }
        #expect(recording.phase == .recording)
        #expect(await recording.prepareToQuit())
        recording.stop()
    }

    @Test func missingPermissionShowsWhatToDoAndNeverAsks() async throws {
        let setup = try Setup(allowed: false)
        setup.recording.toggle()
        await setup.wait { !setup.recording.fixIt.problems.isEmpty }
        await setup.wait(for: .notRecording)
        #expect(setup.recording.fixIt.problems == [.screenRecording, .microphoneAccess(canAsk: true)])
        #expect(setup.provider.authorizations.isEmpty)
        #expect(setup.sources.isEmpty)
    }

    @Test func refusedMicrophoneCanBeLeftOut() async throws {
        let setup = try Setup()
        setup.provider.authorizations[.microphone] = .denied
        setup.recording.toggle()
        await setup.wait { !setup.recording.fixIt.problems.isEmpty }
        #expect(setup.recording.fixIt.problems == [.microphoneAccess(canAsk: false)])
        await setup.wait(for: .notRecording)
        setup.recording.startRecording(withoutMicrophone: true)
        await setup.wait(for: .recording)
        #expect(!setup.recording.recordsMicrophone)
        #expect(setup.services.settings.recordsMicrophone, "only this recording goes without")
        try await Task.sleep(for: .milliseconds(300))
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        let file = try #require(setup.recording.lastRecording)
        #expect(try await AVURLAsset(url: file.url).loadTracks(withMediaType: .audio).isEmpty)
    }

    @Test func tooLittleSpaceKeepsARecordingFromStarting() async throws {
        let setup = try Setup()
        setup.space.free.withLock { $0 = 1_000_000_000 }
        setup.recording.toggle()
        await setup.wait { !setup.recording.fixIt.problems.isEmpty }
        #expect(setup.recording.fixIt.problems == [.diskFull(freeBytes: 1_000_000_000)])
        #expect(setup.sources.isEmpty)
    }

    @Test func lowSpaceWarnsAndVeryLowSpaceSaves() async throws {
        let setup = try Setup()
        await setup.record()
        setup.space.free.withLock { $0 = 400_000_000 }
        await setup.wait { !setup.recording.problems.isEmpty }
        #expect(setup.recording.problems == [.lowDiskSpace(freeBytes: 400_000_000)])
        setup.space.free.withLock { $0 = 3_000_000_000 }
        await setup.wait { setup.recording.problems.isEmpty }
        #expect(setup.recording.notices.notices.isEmpty)
        setup.space.free.withLock { $0 = 100_000_000 }
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
        #expect(setup.recording.notices.notices.first?.title == "The disk is almost full")
    }

    @Test func lostMicrophoneIsReportedAndRecordingGoesOn() async throws {
        let setup = try Setup()
        setup.script.microphoneLoss = 0.3
        await setup.record()
        await setup.wait { !setup.recording.problems.isEmpty }
        #expect(setup.recording.problems == [.microphoneLost(switchedToDefault: true)])
        #expect(setup.recording.phase == .recording)
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func silentMicrophoneIsReported() async throws {
        let setup = try Setup()
        setup.script.silentMicrophone = [0..<60]
        await setup.record(for: .zero)
        await setup.wait(atMost: .seconds(15)) { !setup.recording.problems.isEmpty }
        #expect(setup.recording.problems == [.microphoneSilent])
        #expect(setup.recording.notices.notices.map(\.title) == ["Your microphone is silent"])
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func timeLimitWarnsAndThenSaves() async throws {
        let setup = try Setup()
        setup.services.settings.timeLimitMinutes = 5
        await setup.record()
        setup.recording.checkTimeLimit(at: 200)
        #expect(setup.recording.notices.notices.isEmpty)
        setup.recording.checkTimeLimit(at: 241)
        #expect(setup.recording.notices.notices.first?.title == "One minute left")
        #expect(setup.recording.phase == .recording)
        setup.recording.checkTimeLimit(at: 300)
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
        #expect(setup.recording.notices.notices.first?.title == "Time limit reached")
    }

    @Test func captureThatEndsByItselfIsSavedAndExplained() async throws {
        let setup = try Setup()
        setup.script.failure = 0.8
        await setup.record(for: .zero)
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
        #expect(setup.recording.notices.notices.first?.title == "The recording ended early")
        #expect(setup.recording.notices.notices.first?.message.contains("went away") == false, "the display is there")
    }

    @Test func captureThatEndsDuringTheCountdownStopsTheStart() async throws {
        let setup = try Setup()
        setup.services.settings.countdown = .five
        setup.script.failure = 0.1
        setup.recording.toggle()
        await setup.wait(for: .countdown)
        await setup.wait(for: .notRecording)
        #expect(setup.recording.dialog.dialog?.title == "The recording could not start")
        #expect(try setup.movies().isEmpty)
    }

    @Test func discardAsksFirstAndLeavesNothing() async throws {
        let setup = try Setup()
        await setup.record()
        setup.recording.confirmDiscard()
        setup.recording.dialog.press("Keep Recording")
        #expect(setup.recording.phase == .recording)
        setup.recording.confirmDiscard()
        setup.recording.dialog.press("Discard")
        #expect(setup.recording.phase == .notRecording)
        #expect(await setup.recording.prepareToQuit())
        #expect(try setup.movies().isEmpty)
        #expect(await RecordingRecovery.interruptedRecordings(in: setup.library).isEmpty)
    }

    @Test func startingOverKeepsOnlyTheSecondTake() async throws {
        let setup = try Setup()
        await setup.record()
        setup.recording.confirmRestart()
        setup.recording.dialog.press("Start Over")
        await setup.wait(for: .recording)
        #expect(setup.sources.count == 2)
        try await Task.sleep(for: .milliseconds(300))
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
    }

    @Test func quittingSavesTheRecording() async throws {
        let setup = try Setup()
        await setup.record()
        #expect(await setup.recording.prepareToQuit())
        #expect(setup.recording.phase == .notRecording)
        #expect(try setup.movies().count == 1)
    }

    @Test func quittingAsksFirstWhileRecording() async throws {
        let setup = try Setup()
        var quits: [Bool] = []
        setup.recording.quit = { quits.append($0) }
        #expect(setup.recording.mayQuit(), "there is nothing to lose")
        await setup.record()
        #expect(!setup.recording.mayQuit())
        setup.recording.dialog.press("Keep Recording")
        #expect(setup.recording.phase == .recording && quits.isEmpty)
        #expect(!setup.recording.mayQuit(), "asks every time")
        setup.recording.dialog.press("Stop and Save")
        #expect(quits == [false])
        #expect(setup.recording.mayQuit())
        #expect(await setup.recording.prepareToQuit())
        #expect(try setup.movies().count == 1)
    }

    @Test func anotherMicrophoneIsUsedRightAway() async throws {
        let setup = try Setup()
        setup.recording.start()
        await setup.record()
        setup.services.settings.microphoneID = "usb"
        await setup.wait { setup.sources.first?.microphoneID == "usb" }
        #expect(setup.sources.first?.microphoneID == "usb")
        setup.services.settings.recordsMicrophone = false
        setup.services.settings.recordsMicrophone = true
        setup.services.settings.microphoneID = "other"
        await setup.wait { setup.sources.first?.microphoneID == "other" }
        #expect(setup.sources.first?.microphoneID == "other", "the last choice wins")
        #expect(setup.recording.problems.isEmpty)
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func aHiddenWindowIsReportedUntilItIsBack() async throws {
        let setup = try Setup()
        let recording = setup.recording
        recording.targets.ownWindows = [
            RecordableWindow(
                id: 7,
                title: "",
                applicationName: "",
                bundleIdentifier: "",
                frame: CGRect(x: 100, y: 100, width: 640, height: 400)
            )
        ]
        recording.targets.choose(recording.targets.ownWindows[0])
        await setup.record()
        let source = try #require(setup.sources.first)
        source.moveWindow(to: WindowPlace(frame: CGRect(x: 200, y: 100, width: 640, height: 400), isVisible: true))
        // Screen coordinates of AppKit start at the bottom.
        await setup.wait { recording.recordedArea?.frame.minX == 200 }
        #expect(recording.recordedArea?.frame == CGRect(x: 200, y: 400, width: 640, height: 400))
        source.moveWindow(to: WindowPlace(frame: CGRect(x: 200, y: 100, width: 640, height: 400), isVisible: false))
        await setup.wait { recording.problems == [.windowHidden] }
        #expect(recording.problems == [.windowHidden])
        source.moveWindow(to: WindowPlace(frame: CGRect(x: 200, y: 100, width: 640, height: 400), isVisible: true))
        await setup.wait { recording.problems.isEmpty }
        #expect(recording.problems.isEmpty)
        #expect(await recording.prepareToQuit())
        #expect(recording.recordedArea == nil)
    }

    @Test func aWindowThatCantBeFollowedIsReported() async throws {
        let setup = try Setup()
        let recording = setup.recording
        await setup.record()
        let source = try #require(setup.sources.first)
        source.reportFollowingWindow(false)
        await setup.wait { !recording.problems.isEmpty }
        #expect(recording.problems == [.windowNotFollowed])
        #expect(recording.notices.notices.map(\.title) == ["The video can’t follow the window"])
        source.reportFollowingWindow(true)
        await setup.wait { recording.problems.isEmpty }
        #expect(recording.problems.isEmpty && recording.notices.notices.isEmpty)
        #expect(await recording.prepareToQuit())
    }

    enum Kind: CaseIterable { case display, area, window }

    /// Another display is unplugged or becomes the main one, or this one gets another resolution.
    @Test(arguments: Kind.allCases) func theRecordedAreaFollowsItsDisplay(_ kind: Kind) async throws {
        let setup = try Setup()
        let recording = setup.recording
        setup.displays = [Setup.display("main", x: 0), Setup.display("other", x: 1440)]
        recording.targets.refreshDisplays()
        // From the top left of the main display.
        func window(x: CGFloat) -> RecordableWindow {
            RecordableWindow(
                id: 7,
                title: "",
                applicationName: "",
                bundleIdentifier: "",
                frame: CGRect(x: x, y: 100, width: 640, height: 400)
            )
        }
        switch kind {
        case .display: recording.targets.choose(setup.displays[1])
        case .area:
            recording.targets.choose(
                SavedRegion(displayUUID: "other", rect: CGRect(x: 100, y: 100, width: 640, height: 400))
            )
        case .window:
            recording.targets.ownWindows = [window(x: 1540)]
            recording.targets.choose(window(x: 1540))
        }
        await setup.record()
        let inset: CGFloat = kind == .display ? 0 : 100
        #expect(recording.recordedArea?.frame.minX == 1440 + inset)

        setup.displays = [Setup.display("other", x: 0)]
        if kind == .window {
            // The window server may be faster than AppKit.
            let place = WindowPlace(frame: window(x: 100).frame, isVisible: true)
            try #require(setup.sources.first).moveWindow(to: place)
            await setup.wait { recording.recordedArea?.frame.minX == 100 }
        }
        recording.displaysChanged()
        let area = try #require(recording.recordedArea)
        #expect(area.displayUUID == "other" && area.frame.minX == inset)
        #expect(area.frame.size == (kind == .display ? setup.displays[0].frame.size : window(x: 0).frame.size))
        #expect(recording.notices.displayUUID == "other")

        // Nothing is known about a display while it is away.
        setup.displays = [Setup.display("main", x: 0)]
        if kind != .window {
            recording.displaysChanged()
            #expect(recording.recordedArea == area)
        }
        #expect(await recording.prepareToQuit())
        recording.displaysChanged()
        #expect(recording.recordedArea == nil)
    }

    @Test func thePickerListensOnlyWhileItIsOpen() async throws {
        let setup = try Setup()
        var environment = setup.recording.environment
        var opened: [String?] = []
        environment.microphoneLevels = { id in
            opened.append(id)
            return AsyncStream { $0.yield(AudioLevel(rms: 0.1, peak: 0.2)) }
        }
        let recording = RecordingCoordinator(services: setup.services, environment: environment)
        let picker = recording.picker
        defer { recording.stop() }
        await setup.record(for: .zero)
        #expect(await setup.recording.prepareToQuit())
        #expect(opened.isEmpty, "recording has a level of its own")
        picker.show()
        #expect(picker.isListening && opened == [nil])
        await setup.wait { picker.meter.loudness > 0 }
        setup.services.settings.microphoneID = "usb"
        await setup.wait { opened.count == 2 }
        #expect(opened.last == "usb")
        let choice = recording.targets.choice
        picker.tab = .camera
        #expect(picker.isListening, "the camera is recorded with sound, too")
        #expect(recording.targets.choice == choice, "looking at the tab chooses nothing")
        picker.close()
        #expect(!picker.isListening && recording.targets.choice == choice)
        picker.show()
        opened.removeLast()
        setup.services.settings.recordsMicrophone = false
        await setup.wait { !picker.isListening }
        #expect(!picker.isListening && picker.meter.loudness == 0)
        picker.close()
        setup.services.settings.recordsMicrophone = true
        try await Task.sleep(for: .milliseconds(50))
        #expect(!picker.isListening && opened.count == 2)
        setup.provider.authorizations[.microphone] = .denied
        setup.services.permissions.refresh()
        picker.show()
        #expect(!picker.isListening && opened.count == 2)
        picker.close()
    }

    @Test func quittingWhileStartingLeavesNothing() async throws {
        let setup = try Setup()
        setup.services.settings.countdown = .five
        setup.recording.toggle()
        #expect(await setup.recording.prepareToQuit())
        #expect(setup.recording.phase == .notRecording)
        #expect(try setup.movies().isEmpty)
    }

    @Test func aWindowForViewersAppearsWhileRecording() async throws {
        let setup = try Setup()
        setup.recording.start()
        await setup.record()
        let windows = setup.services.recordedWindows
        #expect(setup.recording.clicks.panels.count == 3)
        for panel in setup.recording.clicks.panels {
            #expect(windows.windowIDs.contains(CGWindowID(panel.windowNumber)), "click rings")
        }
        #expect(!windows.windowIDs.contains(CGWindowID(setup.recording.countdown.panel.windowNumber)))
        let bubble = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        bubble.isReleasedWhenClosed = false
        let id = CGWindowID(bubble.windowNumber)
        windows.add(bubble)
        await setup.wait { setup.sources[0].visibleWindowIDs.contains(id) }
        #expect(Set(setup.sources[0].visibleWindowIDs) == windows.windowIDs)
        bubble.close()
        await setup.wait { !setup.sources[0].visibleWindowIDs.contains(id) }
        #expect(!setup.sources[0].visibleWindowIDs.contains(id))
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func aFailedWindowUpdateIsTriedAgain() async throws {
        let setup = try Setup()
        let source = ForgetfulSource(failures: 2)
        setup.source = source
        setup.recording.start()
        await setup.record()
        await setup.wait { !source.shown.isEmpty }
        #expect(Set(source.shown) == setup.services.recordedWindows.windowIDs)
        #expect(setup.recording.problems.isEmpty)
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func aWindowThatCannotBeShownIsReported() async throws {
        let setup = try Setup()
        let source = ForgetfulSource(failures: 0)
        setup.source = source
        setup.recording.start()
        await setup.record()
        source.fail(times: .max)
        let board = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        board.isReleasedWhenClosed = false
        setup.services.recordedWindows.add(board)
        await setup.wait { !setup.recording.problems.isEmpty }
        #expect(setup.recording.problems == [.windowMissing])
        #expect(setup.recording.notices.notices.map(\.title) == ["A window may be missing from the video"])
        #expect(setup.recording.phase == .recording)

        // The next attempt is made by itself, a few seconds later.
        source.fail(times: 0)
        await setup.wait { setup.recording.problems.isEmpty }
        #expect(source.shown.contains(CGWindowID(board.windowNumber)))
        #expect(setup.recording.problems.isEmpty && setup.recording.notices.notices.isEmpty)

        // Nobody misses a window that was closed.
        source.fail(times: .max)
        let attempts = source.attempts
        board.close()
        await setup.wait { source.attempts >= attempts + 4 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(setup.recording.problems.isEmpty)
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func savingIsShownAsSoonAsTheCaptureEndsByItself() async throws {
        let setup = try Setup()
        await setup.record(for: .seconds(2))
        setup.sources[0].fail(with: .captureStopped("test"))
        await setup.wait { setup.recording.phase != .recording }
        #expect(setup.recording.phase == .finalizing)
        #expect(try setup.movies().isEmpty, "the file is not ready yet")
        await setup.wait(for: .notRecording)
        #expect(try setup.movies().count == 1)
    }

    @Test func noticesMoveWhenTheirDisplayIsUnplugged() async throws {
        let setup = try Setup()
        let other = Setup.display("other", x: 1440)
        setup.displays.append(other)
        setup.recording.targets.choose(other)
        await setup.record()
        setup.recording.notices.post(RecordingProblem.microphoneSilent.notice)
        #expect(other.frame.contains(setup.recording.notices.panel.frame))
        setup.displays.removeLast()
        setup.recording.displaysChanged()
        #expect(setup.displays[0].frame.contains(setup.recording.notices.panel.frame))
        setup.sources[0].fail(with: .captureStopped("test"))
        await setup.wait(for: .notRecording)
        #expect(setup.recording.notices.notices.first?.message.hasPrefix("The screen or window went away") == true)
        #expect(setup.displays[0].frame.contains(setup.recording.notices.panel.frame))
    }

    @Test func aRefusalDespiteGrantedPermissionStaysListed() async throws {
        let setup = try Setup()
        setup.source = StubbornSource(refusal: .screenRecordingNotPermitted)
        setup.recording.toggle()
        await setup.wait { !setup.recording.fixIt.problems.isEmpty }
        let actions = try #require(setup.recording.fixIt.actions)
        #expect(await actions.check() == [.screenRecording])
        try await Task.sleep(for: .seconds(1.5))
        #expect(setup.recording.fixIt.open == [.screenRecording])
        actions.request(.screenRecording)
        #expect(setup.provider.openedSettings == [.screenRecording])
        setup.recording.fixIt.close()
    }

    @Test func cancellingAndQuittingDoNotWaitForACaptureThatHangs() async throws {
        let setup = try Setup()
        let source = StubbornSource()
        setup.source = source
        setup.recording.toggle()
        await setup.wait { source.isStarting }
        setup.recording.toggle()
        await setup.wait(atMost: .seconds(1)) { setup.recording.phase == .notRecording }
        #expect(setup.recording.phase == .notRecording)
        let start = ContinuousClock.now
        #expect(await setup.recording.prepareToQuit())
        #expect(ContinuousClock.now - start < .seconds(2))
        source.letGo()
        await setup.wait { source.stopsAfterStart > 0 }
        #expect(source.stopsAfterStart > 0, "a stream that started after all is stopped")
        #expect(try setup.movies().isEmpty)
    }

    @Test func aFailedSaveIsReportedAlthoughTheNextRecordingRuns() async throws {
        let setup = try Setup()
        await setup.record()
        await setup.recording.offerRecovery(after: RecordingError.writingFailed("test"))
        #expect(setup.recording.dialog.dialog == nil)
        #expect(setup.recording.notices.notices.map(\.title) == ["Your last recording could not be saved"])
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func quittingWhileSavingOpensNothingUnlessTheAppKeepsRunning() async throws {
        let setup = try Setup()
        var opened: [URL] = []
        setup.recording.openForReview = { opened.append($0) }
        await setup.record()
        setup.recording.toggle()
        #expect(setup.recording.phase == .finalizing)
        #expect(await setup.recording.prepareToQuit())
        #expect(try setup.movies().count == 1 && opened.isEmpty)
        setup.recording.quitWasRefused()
        #expect(opened == [try #require(setup.recording.lastRecording).url])
        setup.recording.toggle()
        #expect(setup.recording.phase == .preparing, "recording works again")
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func aRecordingIsSavedAlthoughTheServicesAreGone() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        provider.authorizations = [.screenRecording: .granted, .microphone: .granted]
        var services: AppServices? = AppServices(
            configuration: try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path]),
            permissionProvider: provider
        )
        services?.settings.countdown = .off
        weak let gone = services
        var environment = RecordingEnvironment.standard(for: try #require(services).configuration)
        environment.orderFront = { _ in }
        let recording = RecordingCoordinator(services: try #require(services), environment: environment)
        recording.targets.choose(try #require(environment.displays().first))
        recording.toggle()
        #expect(await eventually { recording.phase == .recording })
        services = nil
        #expect(gone == nil)
        try await Task.sleep(for: .milliseconds(300))
        recording.picker.show()
        recording.toggle()
        #expect(await eventually { recording.phase == .notRecording })
        #expect(recording.lastRecording != nil)
        recording.stop()
    }

    @Test func interruptedRecordingIsOfferedButNotTheRunningOne() async throws {
        let setup = try Setup()
        await setup.record(for: .seconds(3))
        await setup.recording.offerRecovery()
        #expect(setup.recording.dialog.dialog == nil, "it is being written now")

        // A copy of a file being written is what a crash leaves behind.
        let folder = setup.library.appending(path: ".inprogress")
        let name = try #require(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".mov") }
        )
        let crashed = folder.appending(path: "2026-01-05 09.30 – Crashed.mov")
        try FileManager.default.copyItem(at: folder.appending(path: name), to: crashed)
        #expect(await setup.recording.prepareToQuit())

        await setup.recording.offerRecovery()
        #expect(setup.recording.dialog.dialog?.title == "A recording was interrupted")
        setup.recording.dialog.press("Recover")
        await setup.recording.recoveryFinished()
        #expect(try setup.movies().contains("2026-01-05 09.30 – Crashed.mp4"))
        #expect(!FileManager.default.fileExists(atPath: crashed.path))
    }

    @Test func aNewRecordingGoesToTheSandboxClipboard() async throws {
        let setup = try Setup()
        let count = NSPasteboard.general.changeCount
        await setup.record()
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        let file = try #require(setup.recording.lastRecording)
        let pasteboard = setup.recording.environment.pasteboard
        let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        #expect(copied as? [URL] == [file.url])
        #expect(setup.recording.notices.notices.map(\.title) == ["Recording copied"])
        #expect(NSPasteboard.general.changeCount == count)

        setup.services.settings.copiesNewRecordings = false
        pasteboard.clearContents()
        await setup.record()
        setup.recording.toggle()
        await setup.wait(for: .notRecording)
        #expect(setup.recording.lastRecording?.url != file.url)
        #expect((pasteboard.readObjects(forClasses: [NSURL.self]) ?? []).isEmpty)
    }

    @Test func screenshotGoesToAFileAndTheSandboxClipboard() async throws {
        let setup = try Setup()
        let count = NSPasteboard.general.changeCount
        let url = try #require(await setup.recording.captureScreenshot())
        #expect(setup.shutters == 1)
        #expect(url.pathExtension == "png" && FileManager.default.fileExists(atPath: url.path))
        #expect(setup.recording.environment.pasteboard.data(forType: .png) != nil)
        #expect(NSPasteboard.general.changeCount == count)
    }

    @Test func noShutterSoundWithoutAScreenshot() async throws {
        let setup = try Setup(allowed: false)
        #expect(await setup.recording.captureScreenshot() == nil)
        #expect(setup.shutters == 0)
    }
}

/// Generated picture and sound, with a capture that does not always accept another list of windows.
private final class ForgetfulSource: CaptureSource {
    private struct State {
        var failuresLeft: Int
        var attempts = 0
        var shown: [CGWindowID] = []
    }

    private let source: SyntheticCaptureSource = {
        var script = SyntheticCaptureSource.Script()
        script.screenSize = CGSize(width: 320, height: 180)
        return SyntheticCaptureSource(script: script)
    }()
    private let state: Mutex<State>

    init(failures: Int) { state = Mutex(State(failuresLeft: failures)) }

    var shown: [CGWindowID] { state.withLock(\.shown) }
    var attempts: Int { state.withLock(\.attempts) }
    func fail(times: Int) { state.withLock { $0.failuresLeft = times } }

    func now() -> CMTime { source.now() }
    func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize { try await source.start(configuration, handler: handler) }
    func stop() async { await source.stop() }
    func useDefaultMicrophone() async throws { try await source.useDefaultMicrophone() }
    func updateVisibleWindows(_ ids: [CGWindowID]) async throws {
        try state.withLock {
            $0.attempts += 1
            guard $0.failuresLeft == 0 else {
                $0.failuresLeft -= 1
                throw RecordingError.captureStopped("test")
            }
            $0.shown = ids
        }
    }
}

/// A capture that macOS refuses, or that does not answer until it is let go.
private final class StubbornSource: CaptureSource {
    private struct State {
        var isStarting = false
        var isFree = false
        var hasStarted = false
        var stopsAfterStart = 0
    }

    private let refusal: RecordingError?
    private let state = Mutex(State())

    init(refusal: RecordingError? = nil) { self.refusal = refusal }

    var isStarting: Bool { state.withLock { $0.isStarting } }
    var stopsAfterStart: Int { state.withLock { $0.stopsAfterStart } }
    func letGo() { state.withLock { $0.isFree = true } }

    func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }

    func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        if let refusal { throw refusal }
        state.withLock { $0.isStarting = true }
        while !state.withLock(\.isFree) { try? await Task.sleep(for: .milliseconds(10)) }
        state.withLock { $0.hasStarted = true }
        return CGSize(width: 320, height: 180)
    }

    func stop() async { state.withLock { if $0.hasStarted { $0.stopsAfterStart += 1 } } }
    func useDefaultMicrophone() async throws {}
}
