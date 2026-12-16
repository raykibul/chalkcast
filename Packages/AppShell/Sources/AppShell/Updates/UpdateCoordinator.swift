import AppKit
import Observation

/// Checks for new versions, and shows the About window.
@MainActor
@Observable
final class UpdateCoordinator: FeatureCoordinator, AppUpdaterDelegate {
    /// Found by a background check and not looked at yet.
    private(set) var foundVersion: String?
    /// False without a feed and in a sandbox; then nothing about updates is shown.
    var isAvailable: Bool { updater != nil }
    var allowsUpdateChecks: Bool { services.state.recordingPhase == .notRecording }

    var checksAutomatically: Bool {
        get {
            access(keyPath: \.checksAutomatically)
            return updater?.checksAutomatically ?? false
        }
        set { withMutation(keyPath: \.checksAutomatically) { updater?.checksAutomatically = newValue } }
    }

    private var updater: (any AppUpdater)?
    private var isCheckPutOff = false
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private unowned let services: AppServices
    @ObservationIgnored private let isSandboxed: Bool
    @ObservationIgnored private let infoDictionary: [String: Any]?
    @ObservationIgnored private let makeUpdater: (@MainActor () -> any AppUpdater)?
    @ObservationIgnored private(set) lazy var aboutWindow = AboutWindow(services: services)

    init(
        services: AppServices,
        isSandboxed: Bool,
        infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
        retryDelay: Duration = .seconds(5),
        makeUpdater: (@MainActor () -> any AppUpdater)?
    ) {
        self.services = services
        self.isSandboxed = isSandboxed
        self.infoDictionary = infoDictionary
        self.retryDelay = retryDelay
        self.makeUpdater = makeUpdater
    }

    func start() {
        guard !isSandboxed, UpdateFeed(infoDictionary: infoDictionary) != nil,
            let updater = makeUpdater?()
        else { return }
        do {
            try updater.start(delegate: self)
            self.updater = updater
            observeChanges(of: self) {
                if $0.isCheckPutOff, $0.allowsUpdateChecks { $0.retrySoon() }
            }
        } catch {
            log.error("Updater did not start: \(error, privacy: .public)")
        }
    }

    func stop() {}

    func checkForUpdates() {
        guard let updater, allowsUpdateChecks else { return }
        services.annotation.uncoverWindows()
        NSApp.activate()
        updater.checkForUpdates()
    }

    func updateCheckWasPutOff() { isCheckPutOff = true }

    /// Saving has just ended, and the updater may still be busy with the check it gave up.
    private func retrySoon() {
        Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            // After the next recording, if that has started meanwhile.
            guard let self, isCheckPutOff, allowsUpdateChecks else { return }
            isCheckPutOff = false
            if checksAutomatically { updater?.checkInBackground() }
        }
    }

    func updateFound(version: String?) { foundVersion = version }

    func selfTest(_ test: SelfTest) async throws {
        test.check("no updater in a sandbox", !isAvailable)
        aboutWindow.show()
        await test.check("About window is open") { aboutWindow.window?.isVisible == true }
        guard let window = aboutWindow.window, let content = window.contentView else { return }
        test.check(
            "About window stays out of recordings",
            services.captureExclusions.windowIDs.contains(CGWindowID(window.windowNumber))
        )
        await test.snapshot(content, as: "about")
        test.check("third-party notices are in the app", !AppInformation.main.notices.isEmpty)
        test.check("notices button works", await test.click("Third-Party Notices", in: window))
        await test.check("notices are shown") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet, let content = sheet.contentView {
            await test.snapshot(content, as: "notices")
            await test.check("notices stay out of recordings") {
                services.captureExclusions.windowIDs.contains(CGWindowID(sheet.windowNumber))
            }
            test.check("notices close", await test.click("Done", in: sheet))
            await test.check("notices are closed") { window.attachedSheet == nil }
        }
        window.close()
        await test.check("About window is gone") {
            aboutWindow.window == nil
                && !services.captureExclusions.windowIDs.contains(CGWindowID(window.windowNumber))
        }
        if let seconds = LaunchTime.secondsUntilReady {
            test.check(
                "launch time is measured",
                seconds < 30,
                "\(seconds.formatted(.number.precision(.fractionLength(2)))) s"
            )
        }
    }
}
