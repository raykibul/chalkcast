import Foundation
import Observation

/// Observable status of the three permissions (spec 9.1).
///
/// macOS sends no notification when a permission changes, so call `refresh()` when the app becomes
/// active, while onboarding is visible, and before every recording.
@MainActor
@Observable
public final class PermissionsManager {
    private var statuses: [Permission: PermissionStatus] = [:]
    @ObservationIgnored private let provider: any PermissionProvider
    @ObservationIgnored private let defaults: UserDefaults

    /// Reads the current state without prompting. `defaults` remembers which permissions were asked for.
    public init(provider: any PermissionProvider = SystemPermissionProvider(), defaults: UserDefaults = .standard) {
        self.provider = provider
        self.defaults = defaults
        refresh()
    }

    /// The status as of the last `refresh()` or `request(_:)`.
    public func status(for permission: Permission) -> PermissionStatus {
        statuses[permission] ?? .notDetermined
    }

    /// Re-reads every permission. Never prompts.
    public func refresh() {
        for permission in Permission.allCases {
            let status = currentStatus(of: permission)
            if statuses[permission] != status { statuses[permission] = status }
        }
    }

    /// Asks the system for access, unless it is already granted, and returns the new status.
    ///
    /// Also worth calling when the status is `.denied`: it prompts if the system's entry was reset, and otherwise
    /// shows nothing.
    ///
    /// For screen recording the system call returns while its dialog is still open, so the first request
    /// normally returns `.denied`. The user then switches Chalkcast on in System Settings, and macOS may only
    /// report the change after a relaunch: offer both "Open System Settings" and "Quit and reopen".
    @discardableResult
    public func request(_ permission: Permission) async -> PermissionStatus {
        refresh()
        if status(for: permission) != .granted {
            // Asked even when "denied": the user may have reset permissions, and otherwise it does nothing.
            await provider.requestAccess(to: permission)
            rememberAsked(permission)
            refresh()
        }
        return status(for: permission)
    }

    /// Opens the pane of System Settings where the user can change this permission.
    public func openSystemSettings(for permission: Permission) {
        provider.openSystemSettings(for: permission)
    }

    private func currentStatus(of permission: Permission) -> PermissionStatus {
        switch provider.authorization(for: permission) {
        case .granted:
            // If access disappears later, that is a loss to explain, not a first-time question.
            rememberAsked(permission)
            return .granted
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        case .notGranted: return wasAsked(permission) ? .denied : .notDetermined
        }
    }

    private func askedKey(_ permission: Permission) -> String { "permissions.asked.\(permission.rawValue)" }

    private func wasAsked(_ permission: Permission) -> Bool { defaults.bool(forKey: askedKey(permission)) }

    private func rememberAsked(_ permission: Permission) {
        if !wasAsked(permission) { defaults.set(true, forKey: askedKey(permission)) }
    }
}
