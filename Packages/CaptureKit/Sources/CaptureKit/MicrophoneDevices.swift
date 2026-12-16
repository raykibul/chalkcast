import AVFoundation

public struct MicrophoneDevice: Sendable, Identifiable, Equatable {
    /// For `RecordingConfiguration.microphoneID`; stays the same across launches.
    public var id: String
    public var name: String
}

/// Connected microphones. Listing them needs no permission and does not switch any on.
public enum MicrophoneDevices {
    public static func all() -> [MicrophoneDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external],
            mediaType: .audio,
            position: .unspecified
        ).devices.map { MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The device with `id`, or the system default when `id` is nil or not connected.
    public static func current(id: String?) -> MicrophoneDevice? {
        if let id, let device = all().first(where: { $0.id == id }) { return device }
        return AVCaptureDevice.default(for: .audio).map { MicrophoneDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The new list whenever a device is connected or disconnected.
    public static func changes() -> AsyncStream<[MicrophoneDevice]> {
        AsyncStream { continuation in
            let names = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification]
            // Safe: the tokens are only handed back to the thread-safe notification center.
            nonisolated(unsafe) let tokens = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                    continuation.yield(all())
                }
            }
            continuation.onTermination = { _ in tokens.forEach(NotificationCenter.default.removeObserver) }
        }
    }

    /// The microphone mode in use (standard, voice isolation, wide spectrum). Only the teacher can change it.
    public static var activeMode: AVCaptureDevice.MicrophoneMode { AVCaptureDevice.activeMicrophoneMode }

    /// Opens the system's microphone mode picker.
    public static func showModePicker() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
}
