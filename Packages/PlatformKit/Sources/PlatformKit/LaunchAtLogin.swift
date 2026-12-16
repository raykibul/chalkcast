import ServiceManagement

/// Opens Chalkcast when the user logs in. The system owns this state, so read it instead of storing a copy.
public enum LaunchAtLogin {
    public enum Status: Sendable {
        case enabled
        case disabled
        /// Registered, but the user has to allow it in System Settings > General > Login Items.
        case requiresApproval
    }

    public static var status: Status { Status(SMAppService.mainApp.status) }

    /// Throws when macOS refuses, for example for an unsigned build. Read `status` again afterwards.
    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    public static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

extension LaunchAtLogin.Status {
    init(_ status: SMAppService.Status) {
        switch status {
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        case .notRegistered, .notFound: self = .disabled
        @unknown default: self = .disabled
        }
    }
}
