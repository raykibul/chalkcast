import Foundation
import Testing

@testable import AppShell

@MainActor
@Suite struct UpdateTests {
    /// The test vector from RFC 8032, not a key anyone signs with.
    nonisolated static let publicKey = "11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo="
    nonisolated static let configured = ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": publicKey]

    final class FakeUpdater: AppUpdater {
        var checksAutomatically = true
        private(set) var checks = 0
        private(set) weak var delegate: (any AppUpdaterDelegate)?
        var failure: (any Error)?

        func start(delegate: any AppUpdaterDelegate) throws {
            if let failure { throw failure }
            self.delegate = delegate
        }
        func checkForUpdates() { checks += 1 }
        private(set) var backgroundChecks = 0
        func checkInBackground() { backgroundChecks += 1 }
    }

    private let sandbox: Sandbox
    private let services: AppServices

    init() throws {
        sandbox = try Sandbox()
        services = sandbox.makeServices()
    }

    /// As in a normal launch. The settings behind it stay in the sandbox.
    private func start(_ updater: FakeUpdater) -> UpdateCoordinator {
        let updates = UpdateCoordinator(
            services: services,
            isSandboxed: false,
            infoDictionary: Self.configured,
            retryDelay: .milliseconds(50)
        ) {
            updater
        }
        updates.start()
        return updates
    }

    @Test(arguments: [
        [:],
        ["SUFeedURL": "", "SUPublicEDKey": ""],
        ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": ""],
        ["SUFeedURL": "https://example.com/appcast.xml", "SUPublicEDKey": "c2hvcnQ="],
        ["SUFeedURL": "", "SUPublicEDKey": publicKey],
        ["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": publicKey],
        ["SUFeedURL": "https:///appcast.xml", "SUPublicEDKey": publicKey],
    ])
    func noUpdaterWithoutCompleteFeed(info: [String: String]) {
        let updates = UpdateCoordinator(services: services, isSandboxed: false, infoDictionary: info) {
            Issue.record("made an updater")
            return FakeUpdater()
        }
        updates.start()
        #expect(!updates.isAvailable)
    }

    @Test func noUpdaterInSandboxEvenWithFeed() {
        let updates = UpdateCoordinator(services: services, isSandboxed: true, infoDictionary: Self.configured) {
            Issue.record("made an updater")
            return FakeUpdater()
        }
        updates.start()
        #expect(!updates.isAvailable)
    }

    @Test func updaterThatFailsToStartIsNotOffered() {
        let updater = FakeUpdater()
        updater.failure = CocoaError(.featureUnsupported)
        let updates = start(updater)
        #expect(!updates.isAvailable)
    }

    @Test func foundVersionIsOfferedAndSwitchReachesUpdater() {
        let updater = FakeUpdater()
        let updates = start(updater)
        #expect(updates.isAvailable && updates.checksAutomatically)

        updater.delegate?.updateFound(version: "1.2")
        #expect(updates.foundVersion == "1.2")
        updater.delegate?.updateFound(version: nil)
        #expect(updates.foundVersion == nil)

        updates.checksAutomatically = false
        #expect(!updater.checksAutomatically)
    }

    @Test func nothingIsCheckedWhileRecording() {
        let updater = FakeUpdater()
        let updates = start(updater)
        services.state.transitionRecording(to: .preparing)
        #expect(updater.delegate?.allowsUpdateChecks == false)
        updates.checkForUpdates()
        #expect(updater.checks == 0)
        services.state.transitionRecording(to: .notRecording)
        #expect(updater.delegate?.allowsUpdateChecks == true)
    }

    @Test func checkPutOffByARecordingIsMadeUpForOnce() async {
        let updater = FakeUpdater()
        let updates = start(updater)
        services.state.transitionRecording(to: .preparing)
        updater.delegate?.updateCheckWasPutOff()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(updater.backgroundChecks == 0)

        services.state.transitionRecording(to: .notRecording)
        #expect(await eventually { updater.backgroundChecks == 1 })
        services.state.transitionRecording(to: .preparing)
        services.state.transitionRecording(to: .notRecording)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(updater.backgroundChecks == 1)
        withExtendedLifetime(updates) {}
    }

    @Test func checkPutOffWaitsForTheNextRecordingToo() async {
        let updater = FakeUpdater()
        let updates = start(updater)
        services.state.transitionRecording(to: .preparing)
        updater.delegate?.updateCheckWasPutOff()
        services.state.transitionRecording(to: .notRecording)
        try? await Task.sleep(for: .milliseconds(10))
        services.state.transitionRecording(to: .preparing)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(updater.backgroundChecks == 0)
        services.state.transitionRecording(to: .notRecording)
        #expect(await eventually { updater.backgroundChecks == 1 })
        withExtendedLifetime(updates) {}
    }

    @Test func checkPutOffIsDroppedWhenChecksAreTurnedOff() async {
        let updater = FakeUpdater()
        let updates = start(updater)
        services.state.transitionRecording(to: .preparing)
        updater.delegate?.updateCheckWasPutOff()
        updates.checksAutomatically = false
        services.state.transitionRecording(to: .notRecording)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(updater.backgroundChecks == 0)
    }

    @Test func noticesAreSplitByProject() {
        let information = AppInformation(
            infoDictionary: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "34"],
            notices: "# Notices\n\nIntro\n\n## One\n\nMIT\nText\n\n## Two\n\nBSD\n"
        )
        #expect(information.version == "Version 1.2 (34)")
        #expect(information.notices.map(\.name) == ["One", "Two"])
        #expect(information.notices.map(\.text) == ["MIT\nText", "BSD"])
        #expect(AppInformation(infoDictionary: nil, notices: nil).notices.isEmpty)
    }
}
