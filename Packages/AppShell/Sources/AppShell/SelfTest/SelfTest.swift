import AppKit
import SwiftUI

/// What a feature's `selfTest(_:)` uses to report. See `LaunchConfiguration.selfTestFolder`.
@MainActor
final class SelfTest {
    let report: SelfTestReport
    fileprivate(set) var feature = ""

    init(report: SelfTestReport) { self.report = report }

    /// Records a named check. Do not put personal data in `detail`.
    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        report.add(.init(feature: feature, name: name, passed: passed, detail: detail))
    }

    /// Records whether `condition` becomes true in time.
    func check(_ name: String, within timeout: Duration = .seconds(3), until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        check(name, condition(), condition() ? "" : "not within \(timeout)")
    }

    /// Saves `<feature>-<name>.png`.
    func save(_ image: CGImage?, as name: String) {
        guard let image, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            check("picture \(name)", false, "no image")
            return
        }
        report.save(data, as: "\(feature)-\(name).png")
    }

    /// Saves pictures of a view in light and dark mode. Metal and video layers stay empty; render those yourself.
    func snapshot(_ view: NSView, as name: String) async {
        let host: any NSAppearanceCustomization = view.window ?? view
        let original = host.appearance
        defer { host.appearance = original }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            host.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(for: .milliseconds(250))
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            if let bitmap { view.cacheDisplay(in: view.bounds, to: bitmap) }
            save(bitmap?.cgImage, as: "\(name)-\(suffix)")
        }
    }

    /// Like `snapshot(_:as:)`, for a SwiftUI view that is not on screen, such as a settings pane.
    func snapshot(_ content: some View, as name: String) async {
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setContentSize(host.fittingSize)
        await snapshot(host, as: name)
        window.close()
    }
}

/// Runs the self-test steps of every feature, then quits the app. Being the last feature asked before quitting, it also
/// tests that quitting waits, and that a refusal keeps the app running.
@MainActor
final class SelfTestRunner: FeatureCoordinator {
    private unowned let services: AppServices
    private let test: SelfTest
    private var isFinished = false
    private var quitPreparations = 0
    private var hasFinishedPreparing = false

    init(services: AppServices, folder: URL) {
        self.services = services
        test = SelfTest(report: SelfTestReport(folder: folder))
    }

    func start() {
        test.report.startWatchdog(after: 180)
        Task {
            for feature in services.features where feature !== self {
                test.feature = "\(type(of: feature))".replacing("Coordinator", with: "").replacing(
                    "Controller",
                    with: ""
                )
                do {
                    try await feature.selfTest(test)
                } catch {
                    test.check("steps ran to the end", false, "\(error)")
                }
            }
            test.feature = "Quit"
            isFinished = true
            // From a task, which is where calling `terminate` directly would hang.
            services.quit()
            await test.check("a refusal keeps the app running") { quitPreparations == 1 }
            try? await Task.sleep(for: .milliseconds(200))
            services.quit()
            services.quit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.services.quit() } }
        }
    }

    func prepareToQuit() async -> Bool {
        guard isFinished else { return true }
        quitPreparations += 1
        if quitPreparations == 1 { return false }
        try? await Task.sleep(for: .seconds(1))
        hasFinishedPreparing = true
        return true
    }

    func stop() {
        test.check("waits for unfinished work", hasFinishedPreparing)
        test.check("prepares once for several requests", quitPreparations == 2, "\(quitPreparations)")
        // AppKit always quits with code 0.
        exit(test.report.finish(isComplete: isFinished))
    }
}
