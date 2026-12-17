import CoreMedia
import CoreVideo
import Dispatch

/// One camera picture. BGRA; premultiplied alpha when it comes out of `CameraPipeline`.
// @unchecked: CVPixelBuffer is a thread-safe reference type, and nobody writes to a buffer after it is wrapped here.
public struct CameraFrame: @unchecked Sendable {
    /// Treat as read-only: the same buffer goes to every consumer.
    public let pixelBuffer: CVPixelBuffer
    /// Presentation time on the host clock, the same clock ScreenCaptureKit and microphone samples use.
    public let time: CMTime

    public init(pixelBuffer: CVPixelBuffer, time: CMTime) {
        self.pixelBuffer = pixelBuffer
        self.time = time
    }
}

/// Things that happen to a camera while it runs.
public enum CameraSourceEvent: Sendable, Equatable {
    /// The camera was unplugged or went out of range. Frames stop; the source keeps waiting for it to come back.
    case disconnected
    /// The camera is back and frames are flowing again.
    case reconnected
    /// The Portrait effect from Control Center was switched on or off. It counts as off until a source reports it, and
    /// again after `disconnected` and `failed`.
    case systemPortraitChanged(isActive: Bool)
    /// The camera stopped and could not be restarted.
    case failed
}

public enum CameraSourceError: Error, Equatable {
    /// Camera permission is missing. This module never asks for it; use `PermissionsManager` first.
    case notAuthorized
    /// No camera at all, or the chosen one is not connected.
    case cameraNotFound
    /// Another process or a driver problem prevents using the camera.
    case cannotOpenCamera
}

/// The size of the picture a camera is asked for. One that can't do it delivers what it has.
public enum CameraResolution: Sendable, Equatable {
    case hd720
    case hd1080
}

/// Where camera pictures come from. `CameraPipeline` makes all calls, one at a time and never on the main thread, so
/// `start` and `stop` may block.
public protocol CameraFrameSource: AnyObject, Sendable {
    /// Starts delivering frames. `onFrame` must be called on `queue`; it does the per-frame work before it returns, so
    /// a source should drop pictures that arrive meanwhile instead of queueing them. `onEvent` may be called anywhere.
    func start(
        on queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onEvent: @escaping @Sendable (CameraSourceEvent) -> Void
    ) throws

    /// Stops and releases the camera. Does nothing when not started.
    func stop()
}
