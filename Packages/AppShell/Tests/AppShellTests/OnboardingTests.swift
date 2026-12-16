import Foundation
import PlatformKit
import Testing

@testable import AppShell

@MainActor
@Suite struct OnboardingTests {
    private func services(_ provider: SandboxPermissionProvider) throws -> (AppServices, URL) {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let configuration = try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])
        return (AppServices(configuration: configuration, permissionProvider: provider), folder)
    }

    @Test func showingTheWindowAsksForNothing() throws {
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        let (services, folder) = try services(provider)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onboarding = OnboardingController(services: services) { _ in }
        onboarding.start()
        #expect(onboarding.window != nil && onboarding.step == .welcome)
        for _ in OnboardingController.Step.allCases { onboarding.next() }
        #expect(onboarding.step == .ready)
        #expect(provider.authorizations.isEmpty && provider.openedSettings.isEmpty)
        onboarding.finish()
        #expect(services.settings.hasCompletedOnboarding)

        let later = OnboardingController(services: services) { _ in }
        later.start()
        #expect(later.window == nil, "only on first launch")
    }

    @Test func continuesWithWhatIsMissing() throws {
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        provider.authorizations = [.screenRecording: .granted]
        let (services, folder) = try services(provider)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onboarding = OnboardingController(services: services) { _ in }
        onboarding.start()
        #expect(onboarding.step == .microphone)
        onboarding.finish()
    }

    @Test func settingsOpenOnlyAfterARefusal() async throws {
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        provider.answer = .denied
        let (services, folder) = try services(provider)
        defer { try? FileManager.default.removeItem(at: folder) }
        let onboarding = OnboardingController(services: services) { _ in }
        await onboarding.ask(for: .microphone)
        #expect(provider.authorizations[.microphone] == .denied)
        #expect(provider.openedSettings.isEmpty, "macOS's own question was just shown")
        await onboarding.ask(for: .microphone)
        #expect(provider.openedSettings == [.microphone])
    }

    @Test func anAnswerMayComeAfterTheServicesAreGone() async throws {
        let provider = SandboxPermissionProvider(usesRealScreen: false)
        var (services, folder): (AppServices?, URL) = try services(provider)
        defer { try? FileManager.default.removeItem(at: folder) }
        weak let gone = services
        let onboarding = OnboardingController(services: try #require(services)) { _ in }
        let answer = Task { await onboarding.ask(for: .microphone) }
        services = nil
        #expect(gone == nil)
        await answer.value
        #expect(onboarding.permissions.status(for: .microphone) == .granted)
        onboarding.show()
        #expect(onboarding.window == nil)
    }

    @Test func reopeningKeepsTheLaunchOptions() {
        let app = URL(filePath: "/Applications/Chalkcast.app")
        #expect(
            Relauncher.openArguments(app: app, arguments: ["/x/Chalkcast", "--sandbox", "/tmp/a b"])
                == ["/usr/bin/open", "-n", app.path, "--args", "--sandbox", "/tmp/a b"]
        )
        #expect(Relauncher.openArguments(app: app, arguments: ["/x/Chalkcast"]) == ["/usr/bin/open", "-n", app.path])
    }

    @Test func reopeningWaitsForTheOldProcess() async throws {
        let marker = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        // Runs until its input is closed.
        let old = Process()
        let input = Pipe()
        old.executableURL = URL(filePath: "/bin/cat")
        old.standardInput = input
        try old.run()
        let waiter = Relauncher.waiter(for: old.processIdentifier, thenRun: ["/usr/bin/touch", marker.path])
        try waiter.run()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        try input.fileHandleForWriting.close()
        for _ in 0..<200 where waiter.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }
}
