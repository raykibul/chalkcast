import AppKit
import CameraKit
import PlatformKit
import ScreenCaptureKit
import SwiftUI

extension CameraCoordinator {
    /// Runs against generated cameras. With `--real-screen` it also takes pictures of the bubble's own window, which is
    /// the only way to see what Metal drew.
    func runSelfTest(_ test: SelfTest, services: AppServices) async throws {
        let settings = services.settings
        await test.check("finds the generated cameras") { !cameras.isEmpty }
        let photo = cameras.contains { $0.id == "photo" } ? "photo" : nil

        services.hotkeys.trigger(.toggleCamera)
        await test.check("shortcut shows the bubble", within: .seconds(10)) { status == .running && bubble.isShown }
        test.check("bubble is recorded", !services.captureExclusions.windowIDs.contains(number(of: bubble.panel)))
        await test.check("frames arrive") { pipeline.statistics.deliveredFrames > 10 }
        await testMouse(test)
        try await picture(test, services, "bubble-circle")
        testDragging(test, services)

        settings.shapeChoice = .roundedRect
        settings.sizeChoice = .large
        await test.check("shape and size change live") {
            // Windows have whole points.
            abs(bubble.panel.frame.width - 320 * 16 / 9) < 1 && bubble.panel.frame.height == 320
        }
        try await picture(test, services, "bubble-rectangle")

        if let photo {
            settings.cameraID = photo
            await test.check("switches the camera", within: .seconds(10)) {
                status == .running && pipeline.statistics.deliveredFrames > 5
            }
            settings.backgroundMode = .remove
            await test.check("clicks go through the removed background", within: .seconds(10)) {
                let frame = bubble.panel.frame
                return !bubble.picture.isVisible(at: CGPoint(x: 60, y: frame.height / 2))
                    && bubble.picture.isVisible(at: CGPoint(x: frame.width * 0.42, y: frame.height * 0.65))
            }
            try await picture(test, services, "bubble-removed")
            settings.backgroundMode = .replace
            settings.backgroundReplacement = .builtIn(BuiltInBackground.chalkboard.rawValue)
            try await picture(test, services, "bubble-replaced")
            settings.backgroundMode = .blur
            try await picture(test, services, "bubble-blurred")
        }
        try await testSettingsPane(test, services)

        services.hotkeys.trigger(.toggleCamera)
        test.check("shortcut hides the bubble at once", !bubble.panel.isVisible)
        await test.check("hiding turns the camera off") { status == .off }
        let frames = pipeline.statistics.deliveredFrames
        try await Task.sleep(for: .milliseconds(300))
        test.check("no frame is processed while hidden", pipeline.statistics.deliveredFrames == frames)
    }

    private func number(of window: NSWindow) -> CGWindowID { CGWindowID(max(window.windowNumber, 0)) }

    /// Asks the window server which window a click would hit. Nothing is clicked and the pointer is not moved.
    private func testMouse(_ test: SelfTest) async {
        let panel = bubble.panel
        // The real pointer is somewhere else and keeps being reported as well, so this takes a few attempts.
        func isHit(_ point: CGPoint) -> Bool {
            bubble.pointerMoved(to: point)
            return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber
        }
        try? await Task.sleep(for: .milliseconds(300))
        let frame = panel.frame
        await test.check("the picture can be clicked") { isHit(CGPoint(x: frame.midX, y: frame.midY)) }
        await test.check("clicks beside the circle go through") {
            !isHit(CGPoint(x: frame.minX + 8, y: frame.maxY - 8))
        }
        test.check("the bubble does not take the keyboard", !panel.isKeyWindow && !panel.canBecomeKey)
    }

    private func testDragging(_ test: SelfTest, _ services: AppServices) {
        guard let screen = bubble.currentDisplay?.screen else { return test.check("has a display", false) }
        let middle = CGPoint(x: bubble.panel.frame.midX, y: bubble.panel.frame.midY)
        bubble.pointerDown(at: middle)
        bubble.pointerDragged(to: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        bubble.pointerUp(at: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        let placement = services.settings.bubblePlacements.first
        test.check(
            "a dragged bubble is remembered",
            placement.map { $0.corner == nil && abs($0.center.x - 0.5) < 0.05 } == true
        )
        bubble.move(to: .topLeft)
        test.check("a corner is remembered", services.settings.bubblePlacements.first?.corner == "topLeft")
    }

    private func testSettingsPane(_ test: SelfTest, _ services: AppServices) async throws {
        for mode in [BackgroundMode.blur, .replace] {
            services.settings.backgroundMode = mode
            try await Task.sleep(for: .milliseconds(100))
            await test.snapshot(CameraOptions(services: services), as: "options-\(mode)")
            await test.snapshot(CameraSettingsPane(services: services).frame(width: 560), as: "settings-\(mode)")
        }
        await test.snapshot(CameraControls(services: services).padding(8), as: "controls")
        for status in [PermissionStatus.notDetermined, .denied] {
            await test.snapshot(
                CameraAccessView(status: status, openSettings: {}, ask: {}, cancel: {}),
                as: "access-\(status)"
            )
        }
        let message = CameraNotice.Message(
            "Camera disconnected. The bubble returns when you reconnect it.",
            icon: "video.slash"
        )
        await test.snapshot(CameraNoticeView(message: message).padding(20), as: "notice")

        // The preview by itself: the camera runs for it, and stops with its window.
        turnOff()
        await test.check("camera is off before the preview") { status == .off }
        let window = NSWindow(
            contentRect: .init(x: 200, y: 200, width: 560, height: 620),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: CameraSettingsPane(services: services))
        window.orderFrontRegardless()
        await test.check("the preview starts the camera", within: .seconds(10)) { status == .running }
        test.check("the preview does not show the bubble", !bubble.isShown)
        try await picture(test, services, "settings-window", of: window)
        window.close()
        await test.check("closing the settings turns the camera off") { status == .off }
        turnOn()
        await test.check("the bubble comes back", within: .seconds(10)) { bubble.isShown }
    }

    /// Takes a picture of one of our windows, and of nothing else on the screen.
    private func picture(_ test: SelfTest, _ services: AppServices, _ name: String, of window: NSWindow? = nil)
        async throws
    {
        guard services.configuration.usesRealScreen else { return }
        try await Task.sleep(for: .milliseconds(700))
        let id = number(of: window ?? bubble.panel)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == id }) else {
            return test.check("picture \(name)", false, "window is not on screen")
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(target.frame.width * 2)
        configuration.height = Int(target.frame.height * 2)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        test.save(
            try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
            as: name
        )
    }
}
