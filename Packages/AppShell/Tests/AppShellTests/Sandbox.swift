import Foundation
import PlatformKit

@testable import AppShell

/// A temporary folder with settings of its own, removed with the last reference.
final class Sandbox {
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let configuration: LaunchConfiguration

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        configuration = try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])
    }

    deinit {
        configuration.defaults.removePersistentDomain(forName: folder.appending(path: "settings").path)
        try? FileManager.default.removeItem(at: folder)
    }

    @MainActor
    func makeServices() -> AppServices {
        AppServices(configuration: configuration, permissionProvider: NoPermissions())
    }
}

private struct NoPermissions: PermissionProvider {
    func authorization(for permission: Permission) -> SystemAuthorization { .denied }
    func requestAccess(to permission: Permission) async {}
    func openSystemSettings(for permission: Permission) {}
}

/// Waits for changes that arrive a few main-actor turns later.
@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    return condition()
}
