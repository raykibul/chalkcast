import AVFoundation
import AppKit
import CoreGraphics

/// Something the user has to allow in System Settings before a feature works.
public enum Permission: String, CaseIterable, Sendable {
    case screenRecording
    case camera
    case microphone

    /// The matching pane of System Settings > Privacy & Security.
    public var systemSettingsURL: URL {
        let pane =
            switch self {
            case .screenRecording: "Privacy_ScreenCapture"
            case .camera: "Privacy_Camera"
            case .microphone: "Privacy_Microphone"
            }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
}

/// What the app should assume about a permission.
public enum PermissionStatus: Sendable {
    /// Never asked: `PermissionsManager.request(_:)` shows the system prompt.
    case notDetermined
    /// Asked and refused, or granted once and lost. The user changes it in System Settings.
    ///
    /// For screen recording this can be out of date: macOS does not say when its permission entry was reset (for
    /// example with `tccutil reset`), so the status stays `denied` although the system would prompt again. A fix-it
    /// screen should therefore call `PermissionsManager.request(_:)` as well as offer System Settings.
    case denied
    case granted
}

/// The raw answer from macOS, which is vaguer than `PermissionStatus` for screen recording.
public enum SystemAuthorization: Sendable {
    case notDetermined
    case denied
    case granted
    /// Not granted, and the system does not say whether the user was ever asked.
    case notGranted
}

/// The system calls behind `PermissionsManager`. Tests and previews inject a fake.
@MainActor
public protocol PermissionProvider: Sendable {
    /// Must never show a prompt.
    func authorization(for permission: Permission) -> SystemAuthorization
    /// May show the system prompt.
    func requestAccess(to permission: Permission) async
    func openSystemSettings(for permission: Permission)
}

/// The real provider. Kept free of decisions because it cannot run in tests.
public struct SystemPermissionProvider: PermissionProvider {
    public nonisolated init() {}

    public func authorization(for permission: Permission) -> SystemAuthorization {
        switch permission {
        case .screenRecording: CGPreflightScreenCaptureAccess() ? .granted : .notGranted
        case .camera: captureAuthorization(for: .video)
        case .microphone: captureAuthorization(for: .audio)
        }
    }

    public func requestAccess(to permission: Permission) async {
        switch permission {
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
    }

    public func openSystemSettings(for permission: Permission) {
        NSWorkspace.shared.open(permission.systemSettingsURL)
    }

    private func captureAuthorization(for mediaType: AVMediaType) -> SystemAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: mediaType) {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }
}
