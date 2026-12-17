import AppKit
import CaptureKit
import PlatformKit

/// What a first lesson needs: the right things in the video of a window, on the right display, and a free view of the
/// result. Everything recorded here is a window of this test, so nothing private gets into a file.
extension RecordingCoordinator {
    /// After a recording with drawings and the bubble on, before its review window is closed.
    func testRoomForReview(_ test: SelfTest, _ services: AppServices) async {
        await test.check("the review window opens", within: .seconds(10)) {
            services.library.reviews.values.contains { $0.window.isVisible }
        }
        test.check(
            "no drawing covers it",
            services.annotation.mode == .idle && !services.annotation.whiteboard.isVisible
                && services.annotation.surfaces.values.allSatisfy { $0.panel?.isVisible != true }
        )
        await test.check("and no bubble") { !services.camera.bubble.isShown && !services.camera.bubble.panel.isVisible }
    }

    /// Records a window that is drawn on, moved, resized, sent to another display, hidden and closed.
    func testWindow(_ test: SelfTest, _ services: AppServices) async throws {
        guard let display = targets.displays.first else { return test.check("a display", false) }
        settings.countdown = .off
        settings.showsCursor = false
        settings.highlightsClicks = true
        // Only a window that is released is closed for the window server.
        var released: TestWindow? = TestWindow(
            frame: display.appKitRect(of: CGRect(x: 160, y: 140, width: 640, height: 400))
        )
        guard let id = released.map({ CGWindowID($0.windowNumber) }), let frame = released?.frame else { return }
        let placements = settings.bubblePlacements
        defer {
            released?.close()
            targets.ownWindows = []
            services.camera.turnOff()
            settings.bubblePlacements = placements
            services.annotation.clear()
            services.annotation.setMode(.idle)
            targets.choose(display)
        }
        released?.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(300))
        guard let place = WindowPlace.current(of: id) else {
            return test.check("the window is on screen", false)
        }
        let recordable = RecordableWindow(
            id: id,
            title: "Self-Test",
            applicationName: "Self-Test",
            bundleIdentifier: "",
            frame: place.frame
        )
        targets.ownWindows = [recordable]
        targets.choose(recordable)

        services.annotation.pick(.pen)
        services.annotation.pick(.palette(0))
        services.annotation.pickWidth(3)
        if let overlay = services.annotation.surfaces[display.uuid]?.panel {
            let line = stride(from: CGFloat(100), through: 300, by: 10).map {
                overlay.convertPoint(fromScreen: CGPoint(x: frame.minX + $0, y: frame.maxY - 200))
            }
            await test.drag(line, in: overlay)
        }
        services.annotation.setMode(.pointer)
        services.camera.turnOn()
        await test.check("the bubble is on", within: .seconds(10)) { services.camera.bubble.isShown }
        startRecording()
        await test.check("recording a window starts", within: .seconds(8)) { phase == .recording }
        guard phase == .recording else { return cancelStart() }
        let marks = try await move(released, test, services)
        released?.close()
        released = nil
        await test.check("closing the window ends the recording", within: .seconds(10)) { phase == .notRecording }
        test.check(
            "and says so",
            !notices.notices.isEmpty,
            notices.notices.map(\.title).joined(separator: ", ")
        )
        notices.removeAll()
        guard let file = lastRecording else { return test.check("a file", false) }

        let frames = try await VideoProbe.frames(of: file.url)
        /// The share of a part of the picture, given from 0 to 1, where a color matches.
        func share(_ frame: VideoProbe.Frame, _ rect: CGRect, _ matches: (VideoProbe.Color) -> Bool) -> Double {
            let (width, height) = (CGFloat(frame.image.width), CGFloat(frame.image.height))
            return frame.share(of: rect.applying(CGAffineTransform(scaleX: width, y: height)), matches)
        }
        let first = frames.prefix(20)
        let line = first.map {
            share($0, CGRect(x: 0.2, y: 0.497, width: 0.22, height: 0.006)) { $0.red > 0.6 && $0.green < 0.4 }
        }
        test.check("a drawing is in the video of a window", (line.min() ?? 0) > 0.8, "\(line.min() ?? 0)")
        let rings = first.count {
            share($0, CGRect(x: 0.44, y: 0.76, width: 0.12, height: 0.18)) {
                $0.red > 0.6 && $0.green > 0.5 && $0.blue < 0.45
            } > 0.015
        }
        test.check("click rings too", rings >= 2, "\(rings) frames")
        let shirt = first.map {
            share($0, CGRect(x: 0.6, y: 0.5, width: 0.4, height: 0.5)) { $0.blue > 0.4 && $0.red < 0.3 }
        }
        test.check("and the bubble", (shirt.min() ?? 0) > 0.02, "\(shirt.min() ?? 0)")
        // The window's own gray is in the top middle of every picture, wherever the window is.
        let empty = frames.indices.filter { index in
            share(frames[index], CGRect(x: 0.35, y: 0.05, width: 0.3, height: 0.2)) {
                abs($0.red - 0.5) < 0.12 && abs($0.green - 0.5) < 0.12 && abs($0.blue - 0.5) < 0.12
            } < 0.95
        }
        test.check(
            "no picture without the window",
            empty.isEmpty,
            "\(empty) of \(frames.count) frames, "
                + marks.map { "\($0.name) \(Int($0.time * 30))" }.joined(separator: ", ")
        )
        for index in empty.prefix(3) { test.save(frames[index].image, as: "window-missing-\(index)") }
        for mark in marks {
            let index = Int((mark.time + 0.5) * 30)
            if frames.indices.contains(index) { test.save(frames[index].image, as: "window-\(mark.name)") }
        }
        await testRoomForReview(test, services)
        // Its window opens with an animation.
        try await Task.sleep(for: .milliseconds(700))
        await test.screenshot(as: "screen-review", of: services.library.reviews.values.first?.window.screen)
        try await testReview(test, services, of: file, savesPicture: false)
        await test.check("then the bubble comes back", within: .seconds(10)) { services.camera.bubble.isShown }
        services.annotation.toggleDrawPointer()
        test.check(
            "the drawings come back with the shortcut",
            services.annotation.mode == .draw
                && services.annotation.surfaces[display.uuid]?.controller.document.canvas.figures.isEmpty == false
        )
    }

    /// Does to the recorded window what may happen to one, and returns when.
    private func move(
        _ window: TestWindow?,
        _ test: SelfTest,
        _ services: AppServices
    ) async throws -> [(name: String, time: Double)] {
        guard let window else { return [] }
        let bubble = services.camera.bubble.panel
        test.check("the bubble moves onto the window", window.frame.contains(bubble.frame), "\(bubble.frame)")

        var marks: [(name: String, time: Double)] = []
        let start = ContinuousClock.now
        func mark(_ name: String) { marks.append((name, (ContinuousClock.now - start) / .seconds(1))) }
        mark("start")
        clicks.showRing(at: CGPoint(x: window.frame.midX, y: window.frame.minY + 60))
        try await Task.sleep(for: .seconds(1))
        mark("moving")
        for _ in 0..<40 {
            window.setFrameOrigin(CGPoint(x: window.frame.minX + 6, y: window.frame.minY - 3))
            try await Task.sleep(for: .milliseconds(16))
        }
        mark("moved")
        await test.check("the bubble follows the window") { window.frame.contains(bubble.frame) }
        try await Task.sleep(for: .milliseconds(800))
        mark("resized")
        window.setFrame(window.frame.insetBy(dx: 100, dy: 0), display: true)
        try await Task.sleep(for: .milliseconds(1200))
        if let other = targets.displays.dropFirst().first {
            mark("other display")
            window.setFrame(other.appKitRect(of: CGRect(x: 300, y: 200, width: 640, height: 400)), display: true)
            try await Task.sleep(for: .milliseconds(1200))
            await test.check("the bubble follows to the other display") { window.frame.contains(bubble.frame) }
        } else {
            test.skip("a window goes to another display", "there is only one")
        }
        mark("hidden")
        window.orderOut(nil)
        await test.check("a hidden window is reported") { problems.contains(.windowHidden) }
        try await Task.sleep(for: .seconds(1))
        window.orderFrontRegardless()
        await test.check("until it is back") { !problems.contains(.windowHidden) }
        mark("back")
        try await Task.sleep(for: .milliseconds(1000))
        return marks
    }

    /// Records an area of one display while the bubble belongs to the other.
    func testDisplays(_ test: SelfTest, _ services: AppServices) async throws {
        guard targets.displays.count > 1 else {
            return test.skip("bubble and whiteboard go to the recorded display", "there is only one")
        }
        let (display, other) = (targets.displays[1], targets.displays[0])
        settings.countdown = .off
        let area = CGRect(x: 200, y: 160, width: 800, height: 480)
        let backdrop = Self.backdrop(frame: display.appKitRect(of: area.insetBy(dx: -6, dy: -6)))
        recordedWindows.add(backdrop)
        backdrop.orderFrontRegardless()
        let (placements, isWindowed) = (settings.bubblePlacements, settings.whiteboardIsWindowed)
        defer {
            backdrop.close()
            services.camera.turnOff()
            settings.bubblePlacements = placements
            settings.whiteboardIsWindowed = isWindowed
            targets.choose(other)
        }
        guard try await isCovered(area, on: display, by: backdrop) else {
            return test.check("the backdrop covers the user's screen", false)
        }
        settings.bubblePlacements = [
            BubblePlacement(displayUUID: other.uuid, center: .zero, corner: "topLeft", size: "small")
        ]
        services.camera.turnOn()
        let bubble = services.camera.bubble
        await test.check("the bubble is on the other display", within: .seconds(10)) {
            bubble.isShown && other.frame.contains(bubble.panel.frame)
        }
        let home = bubble.panel.frame
        targets.choose(SavedRegion(displayUUID: display.uuid, rect: area))
        startRecording()
        await test.check("recording an area starts", within: .seconds(8)) { phase == .recording }
        guard phase == .recording else { return cancelStart() }
        let recorded = display.appKitRect(of: area)
        test.check("the bubble moves into the area", recorded.contains(bubble.panel.frame), "\(bubble.panel.frame)")
        try await Task.sleep(for: .seconds(1))
        for windowed in [true, false] {
            settings.whiteboardIsWindowed = windowed
            services.annotation.toggleWhiteboard()
            let frame = services.annotation.whiteboard.panel?.frame ?? .zero
            test.check(
                "the whiteboard opens there, \(windowed ? "in a window" : "full screen")",
                windowed ? recorded.contains(frame) : frame == display.frame,
                "\(frame)"
            )
            try await Task.sleep(for: .milliseconds(600))
            if windowed { services.annotation.toggleWhiteboard() }
        }
        stopRecording()
        await test.check("recording stops", within: .seconds(10)) { phase == .notRecording }
        guard let file = lastRecording else { return test.check("a file", false) }
        let frames = try await VideoProbe.frames(of: file.url)
        let shirt = frames.prefix(20).map { frame in
            frame.share(of: CGRect(x: 0, y: 0, width: frame.image.width / 2, height: frame.image.height / 2)) {
                $0.blue > 0.4 && $0.red < 0.3
            }
        }
        test.check("the bubble is in the video", (shirt.min() ?? 0) > 0.01, "\(shirt.min() ?? 0)")
        if let frame = frames.dropFirst(20).first { test.save(frame.image, as: "displays-bubble") }
        if let frame = frames.last { test.save(frame.image, as: "displays-whiteboard") }
        await testRoomForReview(test, services)
        try await testReview(test, services, of: file, savesPicture: false)
        await test.check("afterwards the bubble is back where it was", within: .seconds(10)) {
            bubble.isShown && bubble.panel.frame == home
        }
    }
}

/// A plain gray window.
private final class TestWindow: NSPanel {
    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        title = "Self-Test"
        contentView = RecordingCoordinator.colored(red: 0.5, green: 0.5, blue: 0.5)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
