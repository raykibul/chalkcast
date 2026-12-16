import AppKit
import CameraKit
import PlatformKit
import ScreenCaptureKit
import SwiftUI

extension CameraCoordinator {
    /// Runs against generated cameras. With `--real-screen` it also takes pictures of the bubble's own window, which is
    /// the only way to see what Metal drew.
    func selfTest(_ test: SelfTest) async throws {
        guard let services else { return }
        await test.check("finds the generated cameras") { !cameras.isEmpty }
        let photo = cameras.contains { $0.id == "photo" } ? "photo" : nil

        services.hotkeys.trigger(.toggleCamera)
        await test.check("shortcut shows the bubble", within: .seconds(10)) { status == .running && bubble.isShown }
        test.check("bubble is recorded", recordedWindows.windowIDs.contains(number(of: bubble.panel)))
        await test.check("frames arrive") { pipeline.statistics.deliveredFrames > 10 }
        await testMouse(test)
        try await picture(test, "bubble-circle")
        testDragging(test)

        settings.shapeChoice = .roundedRect
        settings.sizeChoice = .large
        await test.check("shape and size change live") {
            // Windows have whole points.
            abs(bubble.panel.frame.width - 320 * 16 / 9) < 1 && bubble.panel.frame.height == 320
        }
        try await picture(test, "bubble-rectangle")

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
            try await picture(test, "bubble-removed")
            settings.backgroundMode = .replace
            settings.backgroundReplacement = .builtIn(BuiltInBackground.chalkboard.rawValue)
            try await picture(test, "bubble-replaced")
            settings.backgroundMode = .blur
            try await picture(test, "bubble-blurred")
        }
        await testControlBar(test)
        await testWindowsForClicks(test)
        try await testSettingsPane(test)

        services.hotkeys.trigger(.toggleCamera)
        test.check("shortcut hides the bubble at once", !bubble.panel.isVisible)
        await test.check("hiding turns the camera off") { status == .off }
        let frames = pipeline.statistics.deliveredFrames
        try await Task.sleep(for: .milliseconds(300))
        test.check("no frame is processed while hidden", pipeline.statistics.deliveredFrames == frames)
    }

    private func number(of window: NSWindow) -> CGWindowID { CGWindowID(max(window.windowNumber, 0)) }

    /// The window of ours that a click would hit, according to the window server. Skips other apps, because several test
    /// runs may be on the screen at once.
    private func ownWindow(at point: CGPoint) -> NSWindow? {
        var number = 0
        repeat {
            number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: number)
            if let window = NSApp.window(withWindowNumber: number) { return window }
        } while number > 0
        return nil
    }

    /// Asks the window server which window a click would hit. Nothing is clicked and the pointer is not moved.
    private func testMouse(_ test: SelfTest) async {
        let panel = bubble.panel
        // The real pointer is somewhere else. Each report of it would take back what is set here.
        bubble.followsPointer = false
        defer { bubble.followsPointer = true }
        // The window server may learn of a change a moment later.
        func isHit(_ point: CGPoint) -> Bool {
            bubble.pointerMoved(to: point)
            return ownWindow(at: point) === panel
        }
        try? await Task.sleep(for: .milliseconds(300))
        let frame = panel.frame
        await test.check("the picture can be clicked") { isHit(CGPoint(x: frame.midX, y: frame.midY)) }
        await test.check("clicks beside the circle go through") {
            !isHit(CGPoint(x: frame.minX + 8, y: frame.maxY - 8))
        }
        test.check("the bubble does not take the keyboard", !panel.isKeyWindow && !panel.canBecomeKey)
    }

    private func testDragging(_ test: SelfTest) {
        guard let screen = bubble.currentDisplay?.screen else { return test.check("has a display", false) }
        let middle = CGPoint(x: bubble.panel.frame.midX, y: bubble.panel.frame.midY)
        bubble.pointerDown(at: middle)
        bubble.pointerDragged(to: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        bubble.pointerUp(at: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        let placement = settings.bubblePlacements.first
        test.check(
            "a dragged bubble is remembered",
            placement.map { $0.corner == nil && abs($0.center.x - 0.5) < 0.05 } == true
        )
        bubble.move(to: .topLeft)
        test.check("a corner is remembered", settings.bubblePlacements.first?.corner == "topLeft")
    }

    private func testControlBar(_ test: SelfTest) async {
        guard let bar = services?.controlBar.panel, let content = bar.contentView else {
            return test.check("there is a control bar", false)
        }
        await test.snapshot(content, as: "bar-on")
        test.check("the bar hides the bubble", await test.click("Hide camera", in: bar) && !isOn)
        await test.snapshot(content, as: "bar-off")
        test.check("the bar shows the bubble", await test.click("Show camera", in: bar) && isOn)
        await test.check("with the camera running", within: .seconds(10)) { status == .running }

        test.check("the options open", await test.click("Camera options", in: bar) && bar.childWindows?.count == 1)
        if let popup = bar.childWindows?.first, let options = popup.contentView {
            test.check("above the bubble", popup.level > bubble.panel.level)
            test.check("and not recorded", !recordedWindows.windowIDs.contains(number(of: popup)))
            test.check("without taking the keyboard", !popup.isKeyWindow)
            settings.backgroundMode = .replace
            test.check(
                "a background is picked",
                await test.click("Bookshelf", in: popup)
                    && settings.backgroundReplacement == .builtIn("bookshelf")
            )
            await test.snapshot(options, as: "bar-options")
            await test.screenshot(as: "screen-options", of: bar.screen)
        }
        _ = await test.click("Camera options", in: bar)
        await test.check("a second click closes them") { bar.childWindows?.isEmpty ?? true }
    }

    /// Windows that ask something must not end up behind a full-screen whiteboard.
    private func testWindowsForClicks(_ test: SelfTest) async {
        guard let annotation = services?.annotation else { return }
        if annotation.whiteboard.isVisible { annotation.toggleWhiteboard() }
        annotation.setMode(.idle)
        settings.whiteboardIsWindowed = false

        annotation.toggleWhiteboard()
        test.check("the whiteboard covers the screen", annotation.whiteboard.isFullScreen && annotation.mode == .draw)
        access.show()
        test.check("it makes room for the permission window", !annotation.whiteboard.isVisible)
        test.check("and the mode is the one before the whiteboard", annotation.mode == .idle)
        if let window = access.window {
            let middle = CGPoint(x: window.frame.midX, y: window.frame.midY)
            await test.check("the permission window can be clicked", within: .milliseconds(900)) {
                ownWindow(at: middle) === window
            }
        } else {
            test.check("the permission window opens", false)
        }
        access.close()

        annotation.toggleWhiteboard()
        test.check("the whiteboard comes back", annotation.whiteboard.isFullScreen)
        chooseOwnPicture()
        let panel = NSApp.windows.lazy.compactMap { $0 as? NSOpenPanel }.first { $0.isVisible }
        test.check("the picture chooser opens", panel != nil)
        test.check("without the whiteboard", !annotation.whiteboard.isVisible && annotation.mode == .idle)
        panel?.cancel(nil)
        await test.check("and closes") { panel?.isVisible != true }
    }

    private func testSettingsPane(_ test: SelfTest) async throws {
        guard let services else { return }
        for mode in [BackgroundMode.blur, .replace] {
            settings.backgroundMode = mode
            try await Task.sleep(for: .milliseconds(100))
            await test.snapshot(CameraOptions(services: services), as: "options-\(mode)")
            await test.snapshot(
                SettingsView.pane(CameraSettingsPane(services: services)).frame(width: 560),
                as: "settings-\(mode)"
            )
        }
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
        window.contentView = NSHostingView(
            rootView: SettingsView.pane(CameraSettingsPane(services: services)).frame(width: 560)
        )
        window.setContentSize(window.contentView?.fittingSize ?? .zero)
        window.orderFrontRegardless()
        await test.check("the preview starts the camera", within: .seconds(10)) { status == .running }
        test.check("the preview does not show the bubble", !bubble.isShown)
        try await picture(test, "settings-window", of: window)
        window.close()
        await test.check("closing the settings turns the camera off") { status == .off }
        turnOn()
        await test.check("the bubble comes back", within: .seconds(10)) { bubble.isShown }
    }

    /// Takes a picture of one of our windows, and of nothing else on the screen.
    private func picture(_ test: SelfTest, _ name: String, of window: NSWindow? = nil) async throws {
        guard configuration.usesRealScreen else { return }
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
