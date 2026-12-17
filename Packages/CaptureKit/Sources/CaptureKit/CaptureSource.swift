import CoreGraphics
import CoreMedia

/// A sample on its way from a capture source to the session.
public struct CapturedSample: @unchecked Sendable {
    // Safe: a source hands the buffer over and never changes it afterwards; the session only reads it.
    public let buffer: CMSampleBuffer
    public init(_ buffer: CMSampleBuffer) { self.buffer = buffer }
}

/// What a capture source delivers.
public enum CaptureOutput: Sendable {
    /// `isComplete` is false for frames without new content, which are not written.
    case video(CapturedSample, isComplete: Bool)
    case systemAudio(CapturedSample)
    case microphone(CapturedSample)
    /// The microphone in use went away. The session answers with `useDefaultMicrophone()`.
    case microphoneLost
    /// The recorded window was found, moved, resized, hidden or shown again. Only for `CaptureTarget.window`.
    case window(WindowPlace)
    /// False when the picture could not be turned to where the window is now for a second, and true when it is again.
    case followsWindow(Bool)
    /// Capture ended by itself; nothing follows.
    case stopped(RecordingError)
}

/// Where frames and sound come from: `ScreenCaptureSource` in the app, `SyntheticCaptureSource` in tests and the
/// app's self-test. One source serves one session.
public protocol CaptureSource: Sendable {
    /// Whether samples arrive as they happen. When false the session waits for the encoder instead of dropping frames.
    var isRealTime: Bool { get }

    /// The current time on the clock that stamps the samples.
    func now() -> CMTime

    /// Starts delivering to `handler`, in time order per kind, from any thread. Returns the video size in pixels.
    func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize

    /// Stops delivering. Safe to call more than once.
    func stop() async

    /// Moves microphone capture to the system default device. Throws when there is none.
    func useDefaultMicrophone() async throws

    /// Moves microphone capture to another device, or to the system default for nil. Throws when the source can't; the
    /// microphone in use then stays.
    func useMicrophone(_ id: String?) async throws

    /// Replaces the list of this app's windows that are in the video. Calls made before or during `start` must not get
    /// lost, and of overlapping calls the latest list must win.
    func updateVisibleWindows(_ ids: [CGWindowID]) async throws
}

extension CaptureSource {
    public var isRealTime: Bool { true }
    public func useMicrophone(_ id: String?) async throws {
        guard id == nil else { throw RecordingError.noMicrophone }
        try await useDefaultMicrophone()
    }
    public func updateVisibleWindows(_ ids: [CGWindowID]) async throws {}
}
