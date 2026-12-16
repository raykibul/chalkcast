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
        var script = SyntheticCaptureSource.Script()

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
            environment.displays = {
                [
                    RecordableDisplay(
                        id: 1,
                        uuid: "main",
                        name: "Main",
                        frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                        visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 870)
                    )
                ]
            }
            environment.countdownBeat = .milliseconds(60)
            environment.diskCheckInterval = .milliseconds(50)
            weak var setup: Setup?
            environment.makeSource = {
                let source = SyntheticCaptureSource(script: setup?.script ?? .init())
                setup?.sources.append(source)
                return source
            }
            let space = Space()
            environment.freeBytes = { _ in space.free.withLock { $0 } }
            self.space = space
            recording = RecordingCoordinator(services: services, environment: environment)
            setup = self
            script.screenSize = CGSize(width: 320, height: 180)
        }

        final class Space: Sendable { let free = Mutex<Int64>(50_000_000_000) }
        let space: Space

        isolated deinit {
            recording.stop()
            try? FileManager.default.removeItem(at: folder)
        }

        var library: URL { recording.folder }

        func movies() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: library.path).filter { $0.hasSuffix(".mp4") }
        }

        func wait(for phase: RecordingPhase) async {
            await wait { self.recording.phase == phase }
            #expect(recording.phase == phase)
        }

        func wait(atMost limit: Duration = .seconds(8), until condition: () -> Bool) async {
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

    @Test func quittingWhileStartingLeavesNothing() async throws {
        let setup = try Setup()
        setup.services.settings.countdown = .five
        setup.recording.toggle()
        #expect(await setup.recording.prepareToQuit())
        #expect(setup.recording.phase == .notRecording)
        #expect(try setup.movies().isEmpty)
    }

    @Test func hiddenWindowsFollowTheListWhileRecording() async throws {
        let setup = try Setup()
        await setup.record()
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        setup.services.captureExclusions.add(window)
        setup.recording.start()
        setup.services.captureExclusions.remove(window)
        setup.services.captureExclusions.add(window)
        let id = CGWindowID(window.windowNumber)
        await setup.wait { setup.sources[0].excludedWindowIDs.contains(id) }
        #expect(setup.sources[0].excludedWindowIDs.contains(id))
        // The app's own windows for this feature were on the list from the start.
        #expect(
            setup.sources[0].excludedWindowIDs.contains(CGWindowID(setup.recording.countdown.panel.windowNumber))
        )
        #expect(await setup.recording.prepareToQuit())
    }

    @Test func interruptedRecordingIsOfferedButNotTheRunningOne() async throws {
        let setup = try Setup()
        await setup.record(for: .seconds(3))
        await setup.recording.offerRecovery()
        #expect(setup.recording.dialog.dialog == nil, "it is being written now")

        // A copy of a file being written is what a crash leaves behind.
        let folder = setup.library.appending(path: ".inprogress")
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).first)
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

    @Test func screenshotGoesToAFileAndTheSandboxClipboard() async throws {
        let setup = try Setup()
        let count = NSPasteboard.general.changeCount
        let url = try #require(await setup.recording.captureScreenshot())
        #expect(url.pathExtension == "png" && FileManager.default.fileExists(atPath: url.path))
        #expect(setup.recording.environment.pasteboard.data(forType: .png) != nil)
        #expect(NSPasteboard.general.changeCount == count)
    }
}
