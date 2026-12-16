import AVFoundation

/// A camera the teacher can pick.
public struct CameraDevice: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case builtIn, external, continuity }

    /// Stays the same between launches, so it can be stored in settings.
    public let id: String
    public let name: String
    public let kind: Kind

    public init(id: String, name: String, kind: Kind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// Lists cameras. Looking at the list neither switches a camera on nor asks for permission.
///
/// An iPhone is only recognized as `.continuity` when the app's Info.plist has `NSCameraUseContinuityCameraDeviceType` set
/// to true. Without it, macOS reports the iPhone as a built-in camera.
public enum CameraDevices {
    /// All connected cameras.
    public static func available() -> [CameraDevice] {
        discover().map { device in
            let kind: CameraDevice.Kind =
                switch device.deviceType {
                case .builtInWideAngleCamera: .builtIn
                case .continuityCamera: .continuity
                default: .external
                }
            return CameraDevice(id: device.uniqueID, name: device.localizedName, kind: kind)
        }
    }

    /// The list now and again after every plug or unplug.
    public static func updates() -> AsyncStream<[CameraDevice]> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [CameraDevice].self,
            bufferingPolicy: .bufferingNewest(1)
        )
        let observers = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification].map {
            NotificationObserver($0) { _ in continuation.yield(available()) }
        }
        continuation.onTermination = { _ in
            for observer in observers { observer.cancel() }
        }
        continuation.yield(available())
        return stream
    }

    static func discover() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
    }
}

/// A notification subscription that can be passed between threads and ends with `cancel`.
// @unchecked: the token is immutable and NotificationCenter is thread-safe.
final class NotificationObserver: @unchecked Sendable {
    private let token: any NSObjectProtocol

    init(_ name: Notification.Name, object: AnyObject? = nil, _ handler: @escaping @Sendable (Notification) -> Void) {
        token = NotificationCenter.default.addObserver(forName: name, object: object, queue: nil, using: handler)
    }

    func cancel() { NotificationCenter.default.removeObserver(token) }
}
