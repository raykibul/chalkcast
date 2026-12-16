import Foundation
import Testing

@testable import PlatformKit

@MainActor
private final class FakePermissionProvider: PermissionProvider {
    var answers: [Permission: SystemAuthorization] = [
        .screenRecording: .notGranted, .camera: .notDetermined, .microphone: .notDetermined,
    ]
    /// What the user chooses when prompted.
    var answerWhenAsked: SystemAuthorization?
    var requests: [Permission] = []
    var opened: [Permission] = []

    func authorization(for permission: Permission) -> SystemAuthorization { answers[permission]! }
    func requestAccess(to permission: Permission) async {
        requests.append(permission)
        if let answerWhenAsked { answers[permission] = answerWhenAsked }
    }
    func openSystemSettings(for permission: Permission) { opened.append(permission) }
}

@MainActor
struct PermissionsManagerTests {
    private let temporary = TemporaryDefaults()
    private let provider = FakePermissionProvider()
    private func makeManager() -> PermissionsManager {
        PermissionsManager(provider: provider, defaults: temporary.defaults)
    }

    @Test func nothingIsRequestedUntilTheAppAsks() {
        let manager = makeManager()
        manager.refresh()
        #expect(Permission.allCases.allSatisfy { manager.status(for: $0) == .notDetermined })
        #expect(provider.requests.isEmpty)
    }

    @Test func screenRecordingCountsAsDeniedOnceAskedEvenAfterRelaunch() async {
        #expect(await makeManager().request(.screenRecording) == .denied)
        #expect(makeManager().status(for: .screenRecording) == .denied)
        #expect(makeManager().status(for: .camera) == .notDetermined)
    }

    @Test func screenRecordingGrantedInSystemSettingsShowsAfterRefresh() async {
        let manager = makeManager()
        await manager.request(.screenRecording)
        provider.answers[.screenRecording] = .granted
        manager.refresh()
        #expect(manager.status(for: .screenRecording) == .granted)
    }

    @Test func lostScreenRecordingAccessIsDeniedNotNew() {
        provider.answers[.screenRecording] = .granted
        let manager = makeManager()
        provider.answers[.screenRecording] = .notGranted
        manager.refresh()
        #expect(manager.status(for: .screenRecording) == .denied)
    }

    @Test(arguments: [(SystemAuthorization.granted, PermissionStatus.granted), (.denied, .denied)])
    func requestReturnsTheUsersAnswer(answer: SystemAuthorization, expected: PermissionStatus) async {
        provider.answerWhenAsked = answer
        let manager = makeManager()
        #expect(await manager.request(.camera) == expected)
        #expect(manager.status(for: .camera) == expected)
        #expect(provider.requests == [.camera])
    }

    /// macOS reports a reset of the camera entry, but not of the screen recording entry; there, asking again helps.
    @Test func recoversAfterASystemReset() async {
        provider.answerWhenAsked = .denied
        let manager = makeManager()
        await manager.request(.camera)
        provider.answers[.camera] = .notDetermined
        manager.refresh()
        #expect(manager.status(for: .camera) == .notDetermined)

        provider.answerWhenAsked = .notGranted
        #expect(await manager.request(.screenRecording) == .denied)
        provider.answerWhenAsked = .granted
        #expect(await manager.request(.screenRecording) == .granted)
    }

    @Test func grantedPermissionIsNotRequestedAgain() async {
        provider.answers[.microphone] = .granted
        #expect(await makeManager().request(.microphone) == .granted)
        #expect(provider.requests.isEmpty)
    }

    @Test func opensTheMatchingSettingsPane() {
        makeManager().openSystemSettings(for: .camera)
        #expect(provider.opened == [.camera])
        #expect(Permission.camera.systemSettingsURL.absoluteString.hasSuffix("?Privacy_Camera"))
        #expect(Set(Permission.allCases.map(\.systemSettingsURL)).count == 3)
    }
}
