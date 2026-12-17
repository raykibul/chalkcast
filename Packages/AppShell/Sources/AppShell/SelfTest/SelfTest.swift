import AppKit
import ScreenCaptureKit
import SwiftUI

/// What a feature's `selfTest(_:)` uses to report. See `LaunchConfiguration.selfTestFolder`.
@MainActor
final class SelfTest {
    let report: SelfTestReport
    /// Each has its own time limit.
    fileprivate(set) var feature = "" { didSet { report.limit(feature, to: 120) } }

    private let capturesScreen: Bool

    init(report: SelfTestReport, capturesScreen: Bool) {
        self.report = report
        self.capturesScreen = capturesScreen
    }

    /// Records a named check. Do not put personal data in `detail`.
    func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        report.add(.init(feature: feature, name: name, passed: passed, detail: detail))
    }

    /// Records that a step could not run here, so that nobody takes it for passed.
    func skip(_ name: String, _ reason: String) {
        report.add(.init(feature: feature, name: name, reason: reason))
    }

    /// Records whether `condition` becomes true in time.
    func check(_ name: String, within timeout: Duration = .seconds(3), until condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        var passed = condition()
        while !passed, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            passed = condition()
        }
        // The answer that ended the wait counts. Asking again could give another one.
        check(name, passed, passed ? "" : "not within \(timeout)")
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
    /// Sheets get an `isOpaque` background: macOS draws theirs outside of the view, which leaves white text on nothing.
    func snapshot(_ view: NSView, as name: String, isOpaque: Bool = false) async {
        let host: any NSAppearanceCustomization = view.window ?? view
        let original = host.appearance
        defer { host.appearance = original }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            host.appearance = NSAppearance(named: appearance)
            try? await Task.sleep(for: .milliseconds(250))
            view.layoutSubtreeIfNeeded()
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            if let bitmap { view.cacheDisplay(in: view.bounds, to: bitmap) }
            let image = bitmap?.cgImage
            save(isOpaque ? image.flatMap { $0.onWindowBackground(in: appearance) } : image, as: "\(name)-\(suffix)")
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

extension CGImage {
    /// On the color that windows have in this appearance.
    @MainActor
    func onWindowBackground(in name: NSAppearance.Name) -> CGImage? {
        guard
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            context.setFillColor(NSColor.windowBackgroundColor.cgColor)
        }
        context.fill(frame)
        context.draw(self, in: frame)
        return context.makeImage()
    }
}

// MARK: Input

extension SelfTest {
    /// Sends a mouse event straight to a window, bypassing the system. `location` is in window coordinates.
    func mouse(_ type: NSEvent.EventType, at location: CGPoint, in window: NSWindow, shift: Bool = false) {
        let event = NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: shift ? .shift : [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: type == .leftMouseUp ? 0 : 1
        )
        if let event { window.sendEvent(event) }
    }

    /// Presses at the first point, moves through the others and releases.
    func drag(_ points: [CGPoint], in window: NSWindow, shift: Bool = false) async {
        guard let first = points.first, let last = points.last else { return }
        mouse(.leftMouseDown, at: first, in: window, shift: shift)
        for point in points.dropFirst() {
            try? await Task.sleep(for: .milliseconds(4))
            mouse(.leftMouseDragged, at: point, in: window, shift: shift)
        }
        mouse(.leftMouseUp, at: last, in: window, shift: shift)
    }

    func key(_ characters: String, code: UInt16 = 0, modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: code
        )
        guard let event else { return }
        if modifiers.contains(.command), window.performKeyEquivalent(with: event) { return }
        window.sendEvent(event)
    }

    /// Clicks the button with this VoiceOver label. False if there is none, so this also tests the label.
    func click(_ label: String, in window: NSWindow) async -> Bool {
        // SwiftUI builds its accessibility tree only when something like VoiceOver asks for it.
        let enable = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        NSApp.perform(enable, with: true, with: "AXEnhancedUserInterface")
        var button = window.contentView.flatMap { Self.button(label, in: $0) }
        for _ in 0..<20 where button == nil {
            try? await Task.sleep(for: .milliseconds(50))
            button = window.contentView.flatMap { Self.button(label, in: $0) }
        }
        guard let button else { return false }
        let frame = window.convertFromScreen(button.accessibilityFrame())
        let center = CGPoint(x: frame.midX, y: frame.midY)
        mouse(.leftMouseDown, at: center, in: window)
        try? await Task.sleep(for: .milliseconds(50))
        mouse(.leftMouseUp, at: center, in: window)
        try? await Task.sleep(for: .milliseconds(150))
        return true
    }

    private static func button(_ label: String, in root: AnyObject) -> (any NSAccessibilityElementProtocol)? {
        if root.accessibilityRole?() == .button, root.accessibilityLabel?() == label {
            return root as? any NSAccessibilityElementProtocol
        }
        for child in root.accessibilityChildren?() ?? [] {
            if let found = button(label, in: child as AnyObject) { return found }
        }
        return nil
    }
}

// MARK: Screen

extension SelfTest {
    /// Saves what a display really shows of Chalkcast's own windows, and nothing of other apps. The system moves them
    /// to the top left of the picture, so only their places relative to each other are right. Only with
    /// `--real-screen`, and only if the permission was granted before; otherwise does nothing.
    func screenshot(as name: String, of screen: NSScreen? = NSScreen.screens.first) async {
        guard capturesScreen, let screen, CGPreflightScreenCaptureAccess() else { return }
        do {
            save(try await ownWindows(on: screen), as: name)
        } catch {
            // Fails now and then while windows are opening or closing.
            try? await Task.sleep(for: .milliseconds(500))
            save(try? await ownWindows(on: screen), as: name)
        }
    }

    private func ownWindows(on screen: NSScreen) async throws -> CGImage? {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let windows = content.windows.filter { $0.owningApplication?.processID == ownProcess }
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == number }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.showsCursor = false
        let filter = SCContentFilter(display: display, including: windows)
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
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
        test = SelfTest(
            report: SelfTestReport(folder: folder),
            capturesScreen: services.configuration.usesRealScreen
        )
    }

    func start() {
        test.feature = "Launch"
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
            services.annotation.setMode(.draw)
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
        if quitPreparations == 1 {
            test.check("draw mode ends before features ask anything", services.annotation.mode != .draw)
        }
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
