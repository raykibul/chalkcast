import AppKit
import CaptureKit
import PlatformKit

/// The sound macOS makes for a screenshot.
@MainActor
enum ShutterSound {
    private static let sound = NSSound(
        contentsOf: URL(
            filePath:
                "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        ),
        byReference: true
    )

    /// Silent when "Play user interface sound effects" is off in System Settings, as for the screenshots of macOS.
    static func play() {
        let enabled = UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true
        guard enabled, let sound else { return }
        sound.stop()
        sound.play()
    }
}

struct Microphone: Identifiable, Equatable, Sendable {
    var id: String
    var name: String

    /// Listing microphones needs no permission and does not switch any on.
    static func connected() -> [Microphone] { MicrophoneDevices.all().map { Microphone(id: $0.id, name: $0.name) } }
}

/// Everything the recording flow needs from the outside, so that the sandbox and tests never touch the real screen,
/// microphone or clipboard.
@MainActor
struct RecordingEnvironment {
    var makeSource: @MainActor () -> any CaptureSource
    var camera: @MainActor (AppServices) -> CameraCoordinator = { $0.camera }
    /// The sound of a camera recording. Only `.microphone` is used.
    var makeMicrophone: @MainActor () -> any CaptureSource = { generatedMicrophone() }
    var catalog: any TargetCatalog
    var displays: @MainActor () -> [RecordableDisplay] = RecordableDisplay.connected
    /// Connected microphones; listing them does not switch any on.
    var microphones: @Sendable () -> [Microphone]
    /// The level of a microphone, or of the system default for nil, while nothing is recorded. The microphone is on as
    /// long as somebody listens.
    var microphoneLevels: @MainActor (String?) -> AsyncStream<AudioLevel> = { _ in MicrophoneLevels.synthetic() }
    /// Whether the microphone may be recorded at all. False only when a sandbox records the real screen.
    var allowsMicrophone = true
    var freeBytes: @Sendable (URL) throws -> Int64 = { try DiskSpaceMonitor.freeBytes(at: $0) }
    var diskCheckInterval = Duration.seconds(30)
    var takePicture: @Sendable (CaptureTarget, [CGWindowID]) async throws -> CGImage
    var pasteboard: NSPasteboard
    /// The camera shutter sound of a screenshot. Silent in the sandbox and in tests.
    var playShutter: @MainActor () -> Void = {}
    /// One step of the countdown.
    var countdownBeat = Duration.seconds(1)
    /// Before trying again to tell the capture which windows to show. Grows with every attempt.
    var windowRetryDelay = Duration.milliseconds(300)
    /// Tests keep windows off the screen.
    var orderFront: @MainActor (NSWindow) -> Void = { $0.orderFrontRegardless() }

    static func generatedMicrophone() -> SyntheticCaptureSource {
        var script = SyntheticCaptureSource.Script()
        // Its picture is not used.
        script.screenSize = CGSize(width: 64, height: 36)
        return SyntheticCaptureSource(script: script)
    }

    static func standard(for configuration: LaunchConfiguration) -> RecordingEnvironment {
        let isSandboxed = configuration.sandboxFolder != nil
        // The sandbox must not replace what the user has on the clipboard.
        let pasteboard = isSandboxed ? NSPasteboard.withUniqueName() : .general
        if configuration.usesRealScreen {
            return RecordingEnvironment(
                makeSource: { ScreenCaptureSource() },
                makeMicrophone: {
                    if configuration.usesRealCameraAndMicrophone { return MicrophoneCaptureSource() }
                    return generatedMicrophone()
                },
                catalog: ScreenTargetCatalog(),
                microphones: { isSandboxed ? [] : Microphone.connected() },
                microphoneLevels: {
                    configuration.usesRealCameraAndMicrophone
                        ? MicrophoneLevels.live(of: $0) : MicrophoneLevels.synthetic()
                },
                allowsMicrophone: configuration.usesRealCameraAndMicrophone,
                takePicture: { try await Screenshotter.capture($0, visibleWindowIDs: $1) },
                pasteboard: pasteboard,
                playShutter: { if !isSandboxed { ShutterSound.play() } }
            )
        }
        return RecordingEnvironment(
            makeSource: { SyntheticCaptureSource() },
            catalog: SampleTargetCatalog(),
            microphones: { [Microphone(id: "sample", name: "Sample Microphone")] },
            takePicture: { _, _ in
                guard let image = SamplePicture.make(width: 1920, height: 1080, seed: 2) else {
                    throw RecordingError.screenshotFailed
                }
                return image
            },
            pasteboard: pasteboard
        )
    }
}
