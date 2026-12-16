import PlatformKit

/// Permissions for the sandbox: nothing is granted until asked, and then everything is. Never prompts or changes
/// anything on the Mac.
@MainActor
final class SandboxPermissionProvider: PermissionProvider {
    /// What a request leads to.
    var answer = SystemAuthorization.granted
    var authorizations: [Permission: SystemAuthorization] = [:]
    private(set) var openedSettings: [Permission] = []
    /// With `--real-screen` the real answer counts, since recording depends on it.
    private let real: SystemPermissionProvider?

    nonisolated init(usesRealScreen: Bool) { real = usesRealScreen ? SystemPermissionProvider() : nil }

    func authorization(for permission: Permission) -> SystemAuthorization {
        if permission == .screenRecording, let real { return real.authorization(for: permission) }
        return authorizations[permission] ?? .notDetermined
    }

    func requestAccess(to permission: Permission) async { authorizations[permission] = answer }

    func openSystemSettings(for permission: Permission) { openedSettings.append(permission) }
}
