import AVFoundation
import CoreMediaIO

/// A camera the teacher can pick.
public struct CameraDevice: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable {
        case builtIn, external, continuity
        /// The screen of an iPhone or iPad on a USB cable, which shows its camera app. Needs no Apple Account, unlike
        /// `continuity`. Its pictures need `CameraPipeline.phoneFraming`.
        case phone
    }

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
                case _ where isPhone(device): .phone
                case .builtInWideAngleCamera: .builtIn
                case .continuityCamera: .continuity
                default: .external
                }
            // The same iPhone can also be there as a Continuity Camera.
            let name = kind == .phone ? "\(device.localizedName) (USB)" : device.localizedName
            return CameraDevice(id: device.uniqueID, name: name, kind: kind)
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

    /// Makes macOS list phones on a USB cable, for this process and until it ends. They appear a moment later, as if just
    /// plugged in. Nothing on the phone changes until it is opened like a camera.
    public static func includePhones() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var isAllowed: UInt32 = 1
        let size = UInt32(MemoryLayout.size(ofValue: isAllowed))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        let status = CMIOObjectSetPropertyData(system, &address, 0, nil, size, &isAllowed)
        if status != 0 { log.error("Phones can't be listed: \(status)") }
    }

    static func isPhone(_ device: AVCaptureDevice) -> Bool {
        device.hasMediaType(.muxed) && device.modelID == "iOS Device"
    }

    static func discover() -> [AVCaptureDevice] {
        let cameras = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        ).devices
        // Picture and sound in one, like a camcorder.
        let phones = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external],
            mediaType: .muxed,
            position: .unspecified
        ).devices.filter(isPhone)
        return cameras + phones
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
