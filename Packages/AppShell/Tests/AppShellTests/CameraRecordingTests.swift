import AVFoundation
import AppKit
import CameraKit
import CaptureKit
import PlatformKit
import Synchronization
import Testing

@testable import AppShell

/// Recordings of the camera picture, with a camera that does not exist and generated sound.
@MainActor
@Suite(.serialized) struct CameraRecordingTests {
    @MainActor
    private final class Setup {
        let fixture: CameraFixture
        let recording: RecordingCoordinator

        init(camera permission: SystemAuthorization = .granted, microphone: (any CaptureSource)? = nil) throws {
            let fixture = try CameraFixture(permission: permission)
            self.fixture = fixture
            fixture.permissions.microphone = .granted
            fixture.settings.countdown = .off
            fixture.settings.qualityPreset = "small"
            var environment = RecordingEnvironment.standard(for: fixture.services.configuration)
            environment.orderFront = { _ in }
            environment.camera = { _ in fixture.camera }
            if let microphone { environment.makeMicrophone = { microphone } }
            environment.makeSource = {
                Issue.record("the screen must not be recorded")
                return SyntheticCaptureSource()
            }
            recording = RecordingCoordinator(services: fixture.services, environment: environment)
            recording.openForReview = { _ in }
            recording.targets.chooseCamera()
            recording.start()
        }

        func finish() async {
            _ = await recording.prepareToQuit()
            recording.stop()
            fixture.finish()
        }

        func record(for duration: Duration = .seconds(1)) async {
            recording.toggle()
            #expect(await eventually { self.recording.phase == .recording })
            try? await Task.sleep(for: duration)
        }

        func saved() async throws -> FinishedRecording {
            #expect(await eventually { self.recording.phase == .notRecording })
            return try #require(recording.lastRecording)
        }
    }

    /// Screen recording is not allowed here, and not needed.
    @Test func recordsPictureAndVoiceWithoutTheScreen() async throws {
        let setup = try Setup()
        setup.fixture.settings.recordsSystemAudio = true
        await setup.fixture.show()
        await setup.record()
        #expect(!setup.fixture.bubble.isShown && setup.fixture.camera.isFullFrame)
        #expect(setup.recording.recordsMicrophone && setup.recording.clicks.panels.isEmpty)
        setup.recording.togglePause()
        try await Task.sleep(for: .seconds(1))
        setup.recording.togglePause()
        try await Task.sleep(for: .milliseconds(500))
        setup.recording.toggle()
        let file = try await setup.saved()
        #expect(file.videoSize == CGSize(width: 320, height: 180))
        #expect(file.duration > 1.2 && file.duration < 2.4, "without the pause")
        #expect(file.statistics.framesWritten > 20)
        let tracks = try await AVURLAsset(url: file.url).load(.tracks)
        #expect(tracks.map(\.mediaType).sorted { $0.rawValue < $1.rawValue } == [.audio, .video])
        #expect(await eventually { setup.fixture.bubble.isShown }, "the bubble returns")
        await setup.finish()
    }

    /// The camera is nowhere on the screen, so nothing is moved into the video.
    @Test func nothingMovesAndTheMicrophoneCanBeChanged() async throws {
        let microphone = SyntheticCaptureSource()
        let setup = try Setup(microphone: microphone)
        setup.fixture.displays = [CameraFixture.laptop, CameraFixture.projector]
        await setup.fixture.show()
        let home = setup.fixture.bubble.panel.frame
        await setup.record(for: .milliseconds(300))
        #expect(setup.recording.recordedArea == nil)
        #expect(setup.recording.problems.isEmpty)
        #expect(!setup.recording.mayQuit(), "quitting asks here, too")
        #expect(setup.recording.dialog.dialog != nil)
        setup.recording.dialog.press("Keep Recording")
        setup.fixture.settings.microphoneID = "usb"
        #expect(await eventually { microphone.microphoneID == "usb" })
        setup.recording.toggle()
        _ = try await setup.saved()
        #expect(await eventually { setup.fixture.bubble.isShown })
        #expect(setup.fixture.bubble.panel.frame == home)
        await setup.finish()
    }

    @Test func theCameraIsOffAfterARecording() async throws {
        let setup = try Setup()
        await setup.record(for: .milliseconds(300))
        #expect(setup.fixture.hardware.runningCount == 1)
        setup.recording.confirmDiscard()
        setup.recording.dialog.press("Discard")
        #expect(await eventually { setup.fixture.hardware.runningCount == 0 && !setup.fixture.camera.isFullFrame })
        await setup.finish()
    }

    @Test func aDisconnectedCameraIsReportedAndRecordingGoesOn() async throws {
        let setup = try Setup()
        await setup.record(for: .milliseconds(300))
        setup.fixture.hardware.current?.send(.disconnected)
        #expect(await eventually { setup.recording.problems == [.cameraLost] })
        #expect(setup.recording.phase == .recording)
        setup.fixture.hardware.current?.send(.reconnected)
        #expect(await eventually { setup.recording.problems.isEmpty })
        await setup.finish()
        #expect(setup.recording.lastRecording != nil)
    }

    @Test func aBrokenCameraEndsTheRecordingAndSavesIt() async throws {
        let setup = try Setup()
        await setup.record(for: .milliseconds(600))
        setup.fixture.hardware.current?.send(.failed)
        let file = try await setup.saved()
        #expect(file.duration > 0.4)
        #expect(
            setup.recording.notices.notices.map(\.message) == [
                "The camera stopped working. Everything up to then was saved. It is also on the clipboard, ready to paste."
            ]
        )
        await setup.finish()
    }

    @Test func switchingToAnotherCameraGoesOnInTheSameVideo() async throws {
        let setup = try Setup()
        await setup.record(for: .milliseconds(400))
        setup.fixture.settings.cameraID = "usb"
        #expect(
            await eventually {
                setup.fixture.hardware.current?.id == "usb" && setup.fixture.camera.status == .running
            }
        )
        try await Task.sleep(for: .milliseconds(400))
        #expect(setup.recording.problems.isEmpty)
        setup.recording.toggle()
        let file = try await setup.saved()
        #expect(try await AVURLAsset(url: file.url).loadTracks(withMediaType: .video).count == 1)
        await setup.finish()
    }

    @Test func aMissingPermissionOrCameraIsExplainedBeforehand() async throws {
        let setup = try Setup(camera: .denied)
        setup.recording.toggle()
        #expect(await eventually { setup.recording.fixIt.problems == [.cameraAccess(canAsk: false)] })
        #expect(await eventually { setup.recording.phase == .notRecording })
        #expect(setup.fixture.permissions.requests.isEmpty)
        setup.recording.fixIt.close()

        setup.fixture.permissions.camera = .granted
        setup.fixture.hardware.connect([])
        setup.recording.toggle()
        #expect(await eventually { setup.recording.fixIt.problems == [.noCamera] })
        setup.recording.fixIt.close()
        #expect(setup.fixture.hardware.runningCount == 0)
        await setup.finish()
    }

    @Test func aCameraThatCannotBeOpenedIsExplained() async throws {
        let setup = try Setup()
        setup.fixture.hardware.state.withLock { $0.error = .cannotOpenCamera }
        setup.recording.toggle()
        #expect(await eventually { setup.recording.dialog.dialog?.title == "The recording could not start" })
        #expect(setup.recording.phase == .notRecording && !setup.fixture.camera.isFullFrame)
        await setup.finish()
    }

    /// As in the other tabs: ⌥⌘R must not record only the camera because the teacher had a look at it.
    @Test func lookingAtTheCameraTabChoosesNothing() async throws {
        let setup = try Setup()
        let (picker, targets) = (setup.recording.picker, setup.recording.targets)
        let display = try #require(targets.displays.first)
        targets.choose(display)
        picker.show()
        picker.tab = .camera
        picker.panel?.contentView?.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(targets.choice == .display(uuid: display.uuid))
        picker.tab = .screen
        picker.close()
        #expect(targets.summary == display.name)

        // Start Recording in the tab does choose it.
        picker.show()
        picker.tab = .camera
        picker.start()
        #expect(targets.choice == .camera)
        #expect(await eventually { setup.recording.phase == .recording && setup.fixture.camera.isFullFrame })
        await setup.finish()
    }

    @Test func aScreenshotMeanwhileShowsTheScreen() async throws {
        let setup = try Setup()
        let targets = setup.recording.targets
        guard case .ready(let target) = try await targets.resolve() else {
            Issue.record("the camera is always there")
            return
        }
        #expect(target.capture == .camera && target.name == "Camera")
        #expect(targets.summary == "Camera Only")
        #expect(setup.fixture.settings.recordingTarget == .camera)
        await setup.finish()
    }

    // MARK: - The source

    private func configuration(microphone: Bool = true) -> RecordingConfiguration {
        RecordingConfiguration(
            target: .camera,
            preset: .small,
            codec: .hevc,
            capturesMicrophone: microphone,
            capturesSystemAudio: false,
            outputFolder: .temporaryDirectory
        )
    }

    /// Picture and sound fit together only if their times come from the same clock.
    @Test func pictureAndSoundShareTheClockOfTheSource() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        let source = CameraCaptureSource(
            camera: fixture.camera,
            microphone: RecordingEnvironment.generatedMicrophone()
        )
        let delays = Mutex((picture: [Double](), sound: [Double]()))
        _ = try await source.start(configuration()) { [weak source] output in
            guard let source else { return }
            let now = source.now()
            delays.withLock {
                switch output {
                case .video(let sample, _): $0.picture.append((now - sample.buffer.presentationTimeStamp).seconds)
                case .microphone(let sample): $0.sound.append((now - sample.buffer.presentationTimeStamp).seconds)
                default: break
                }
            }
        }
        #expect(await eventually { delays.withLock { $0.picture.count > 20 && $0.sound.count > 20 } })
        await source.stop()
        let (picture, sound) = delays.withLock { $0 }
        #expect(picture.allSatisfy { $0 >= 0 && $0 < 1 }, "\(picture)")
        #expect(sound.allSatisfy { $0 > -0.1 && $0 < 1 }, "\(sound)")
        // Nothing comes after the end.
        try await Task.sleep(for: .milliseconds(100))
        #expect(delays.withLock { $0.picture.count } == picture.count)
        #expect(await eventually { fixture.hardware.runningCount == 0 })
    }

    @Test func stoppingWhileTheCameraOpensTurnsItOff() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.hardware.connect([])
        let source = CameraCaptureSource(
            camera: fixture.camera,
            microphone: RecordingEnvironment.generatedMicrophone()
        )
        let configuration = configuration()
        let starting = Task { try await source.start(configuration) { _ in } }
        #expect(await eventually { fixture.camera.isFullFrame })
        await source.stop()
        await #expect(throws: RecordingError.self) { try await starting.value }
        #expect(!fixture.camera.isFullFrame)
    }

    @Test func aCameraWithoutPicturesIsGivenUp() async throws {
        let fixture = try CameraFixture()
        defer { fixture.finish() }
        fixture.hardware.connect([])
        let source = CameraCaptureSource(
            camera: fixture.camera,
            microphone: RecordingEnvironment.generatedMicrophone(),
            patience: .milliseconds(100)
        )
        let configuration = configuration(microphone: false)
        await #expect(throws: RecordingError.cameraUnavailable) {
            _ = try await source.start(configuration) { _ in }
        }
        #expect(!fixture.camera.isFullFrame)
    }
}
