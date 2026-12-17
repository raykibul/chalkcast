import AVFoundation
import AppKit
import CameraKit
import CaptureKit
import LibraryKit
import PlatformKit
import SwiftUI

extension RecordingCoordinator {
    /// Uses every window and the whole flow in the running app. With `--real-screen` it also proves which windows end up
    /// in the video, recording nothing but a backdrop of its own.
    func runSelfTest(_ test: SelfTest) async throws {
        guard let services else { return }
        settings.qualityPreset = QualityPreset.small.rawValue
        settings.countdown = .three

        if services.permissions.status(for: .screenRecording) != .granted { await testFixIt(test, services) }
        _ = await services.permissions.request(.screenRecording)
        _ = await services.permissions.request(.microphone)
        guard services.permissions.status(for: .screenRecording) == .granted else {
            test.check("screen recording is allowed", false, "grant it to this build to run this test")
            return
        }

        // With the real screen the pictures in the picker would show private windows.
        if !services.configuration.usesRealScreen { await testPicker(test, services) }
        await testRegionSelector(test, showsPicker: !services.configuration.usesRealScreen)
        if services.configuration.usesRealScreen {
            try await testVisibility(test, services)
            try await testWindow(test, services)
            try await testDisplays(test, services)
        } else {
            try await testFlow(test, services)
            try await testCameraRecording(test, services)
        }
        await testMessages(test)
        await test.snapshot(
            SettingsView.pane(RecordingSettingsPane(services: services)).frame(width: 560),
            as: "settings"
        )
    }

    private func testFixIt(_ test: SelfTest, _ services: AppServices) async {
        services.annotation.toggleWhiteboard()
        toggle()
        await test.check("missing permission opens the fix-it window") { fixIt.panel?.isVisible == true }
        await test.check("a full-screen whiteboard does not cover it") {
            !services.annotation.whiteboard.isVisible && fixIt.panel?.occlusionState.contains(.visible) == true
        }
        test.check("did not start", phase == .notRecording)
        if let view = fixIt.panel?.contentView { await test.snapshot(view, as: "fix-it") }
        fixIt.update(to: [.microphoneAccess(canAsk: false)])
        if let view = fixIt.panel?.contentView { await test.snapshot(view, as: "fix-it-microphone") }
        for (problem, name) in [
            (PreflightProblem.cameraAccess(canAsk: true), "camera-access"), (.noCamera, "no-camera"),
        ] {
            fixIt.update(to: [problem])
            if let view = fixIt.panel?.contentView { await test.snapshot(view, as: "fix-it-\(name)") }
        }
        fixIt.close()
        await test.snapshot(Self.bar(services), as: "bar-idle")
    }

    static func bar(_ services: AppServices) -> some View { ControlBarView(services: services).padding(8) }

    private func testPicker(_ test: SelfTest, _ services: AppServices) async {
        services.annotation.toggleWhiteboard()
        picker.show(reason: "The display you recorded last is not connected.")
        await test.check("a full-screen whiteboard does not cover the picker") {
            !services.annotation.whiteboard.isVisible && picker.panel?.occlusionState.contains(.visible) == true
        }
        if let view = picker.panel?.contentView { await test.snapshot(view, as: "picker-reason") }
        let usesRealCamera = services.configuration.usesRealCameraAndMicrophone
        for tab in TargetPickerWindow.Tab.allCases where tab != .camera || !usesRealCamera {
            picker.tab = tab
            await picker.loaded()
            if tab == .camera {
                await test.check("the picker shows the camera") { services.camera.status == .running }
                // Snapshots leave it out, because it is drawn with Metal.
                await test.check("with its picture") {
                    guard let view = picker.panel?.contentView?.firstDescendant(CameraBubbleView.self) else {
                        return false
                    }
                    return view.isVisible(at: CGPoint(x: view.bounds.midX, y: view.bounds.midY))
                        && view.isVisible(at: CGPoint(x: 10, y: view.bounds.midY))
                }
            }
            if tab == .window, case .loaded(let list) = picker.windows, let first = list.first { picker.choose(first) }
            if let view = picker.panel?.contentView {
                await test.snapshot(view, as: "picker-\(tab.rawValue.lowercased())")
            }
        }
        await test.check("the picker shows the microphone's level") { picker.isListening && picker.meter.loudness > 0 }
        settings.microphoneChoice = .none
        await test.check("not without a microphone") { !picker.isListening }
        settings.microphoneChoice = .automatic
        await test.check("and again with one") { picker.isListening }
        if !usesRealCamera {
            test.check("the camera can be recorded", picker.canStart)
            test.check("looking at it does not choose it", targets.choice != .camera)
        }
        picker.close()
        test.check("picker closes", picker.panel == nil)
        test.check("and stops listening", !picker.isListening && picker.meter.loudness == 0)
        await test.check("and the camera is off again") { services.camera.status == .off }
        if let display = targets.displays.first { targets.choose(display) }
    }

    /// Only with the generated camera: recording the real one is for the teacher to start.
    private func testCameraRecording(_ test: SelfTest, _ services: AppServices) async throws {
        guard !services.configuration.usesRealCameraAndMicrophone else { return }
        let (camera, before) = (services.camera, targets.choice)
        services.settings.backgroundMode = .remove
        camera.turnOn()
        await test.check("the bubble is there", within: .seconds(10)) { camera.bubble.isShown }
        targets.chooseCamera()
        toggle()
        await test.check("camera countdown starts", within: .seconds(15)) { phase == .countdown }
        countdown.skip()
        await test.check("the camera is recorded") { phase == .recording }
        test.check("the bubble is hidden meanwhile", !camera.bubble.isShown)
        await test.check("voice arrives") { meter.loudness > 0 }
        await test.check("for two seconds", within: .seconds(5)) { elapsedSeconds >= 2 }
        services.settings.backgroundMode = .none
        await test.check("and two more", within: .seconds(5)) { elapsedSeconds >= 4 }
        await test.snapshot(Self.bar(services), as: "bar-recording-camera")
        stopRecording()
        await test.check("the camera recording is saved", within: .seconds(10)) { phase == .notRecording }
        await testRoomForReview(test, services)
        if let before, case .display(let uuid) = before,
            let display = targets.displays.first(where: { $0.uuid == uuid })
        {
            targets.choose(display)
        }
        guard let file = lastRecording else { return test.check("a camera file", false) }
        let asset = AVURLAsset(url: file.url)
        let tracks = try await asset.load(.tracks)
        test.check("it has picture and sound", Set(tracks.map(\.mediaType)) == [.video, .audio])
        test.check("no camera frames lost", file.statistics.framesDropped == 0, "\(file.statistics.framesDropped)")
        let generator = AVAssetImageGenerator(asset: asset)
        for (name, second) in [("replaced", 1), ("original", 3.5)] {
            let picture = try await generator.image(at: CMTime(seconds: second, preferredTimescale: 600)).image
            await test.snapshot(Image(decorative: picture, scale: 2), as: "camera-video-\(name)")
        }
        try await testReview(test, services, of: file, savesPicture: false)
        await test.check("then the bubble is back", within: .seconds(10)) { camera.bubble.isShown }
        camera.turnOff()
    }

    /// The selector covers the screen, so it is open for moments only, and closes itself whatever happens here.
    private func testRegionSelector(_ test: SelfTest, showsPicker: Bool) async {
        guard let display = targets.displays.first else { return test.check("a display", false) }
        let region = SavedRegion(displayUUID: display.uuid, rect: CGRect(x: 200, y: 160, width: 640, height: 400))
        var results: [SavedRegion?] = []
        let guardian = Task { [regionSelector] in
            try? await Task.sleep(for: .seconds(3))
            regionSelector.cancel()
        }
        regionSelector.open(on: targets.displays, startingWith: region) { results.append($0) }
        if let view = regionSelector.views.first { await test.snapshot(view, as: "region") }
        regionSelector.cancel()
        guardian.cancel()
        test.check("cancelled region leaves no window", results == [nil] && !regionSelector.isOpen)
        targets.choose(region)
        if showsPicker {
            picker.show()
            await picker.loaded()
            if let view = picker.panel?.contentView { await test.snapshot(view, as: "picker-area-chosen") }
            picker.close()
        }
        targets.choose(display)
    }

    private func testFlow(_ test: SelfTest, _ services: AppServices) async throws {
        func isRecorded(_ window: NSWindow?) -> Bool {
            window.map { recordedWindows.windowIDs.contains(CGWindowID($0.windowNumber)) } ?? false
        }
        services.annotation.toggleWhiteboard()
        test.check("viewers see the whiteboard", isRecorded(services.annotation.whiteboard.panel))
        services.annotation.toggleWhiteboard()
        services.annotation.setMode(.draw)
        test.check(
            "and the drawing overlay",
            services.annotation.surfaces.values.compactMap(\.panel).contains { isRecorded($0) }
        )
        test.check("but not the control bar", !isRecorded(services.controlBar.panel))
        toggle()
        await test.check("countdown starts") { phase == .countdown && countdown.panel.isVisible }
        if let view = countdown.panel.contentView { await test.snapshot(view, as: "countdown") }
        countdown.skip()
        await test.check("recording starts") { phase == .recording }
        test.check("countdown is gone", !countdown.panel.isVisible)
        await test.check("the canvas has the keyboard again") {
            services.annotation.surfaces.values.contains { $0.panel?.isKeyWindow == true }
        }
        if let canvas = services.annotation.surfaces.values.compactMap(\.panel).first(where: \.isKeyWindow) {
            test.key("q", modifiers: .command, in: canvas)
            test.check("⌘Q while drawing only ends drawing", services.annotation.mode == .pointer && isRecording)
        } else {
            test.skip("⌘Q while drawing only ends drawing", "no canvas had the keyboard")
        }
        services.quit()
        await test.check("quitting asks first") { dialog.panel.isVisible && dialog.dialog?.symbol == "record.circle" }
        if let view = dialog.panel.contentView { await test.snapshot(view, as: "quit") }
        dialog.press("Keep Recording")
        test.check("and the recording goes on", phase == .recording && !dialog.panel.isVisible)
        services.camera.turnOn()
        await test.check("the bubble is on", within: .seconds(10)) { services.camera.bubble.isShown }
        await test.snapshot(
            SettingsView.pane(RecordingSettingsPane(services: services)).frame(width: 560),
            as: "settings-recording"
        )
        await test.check("timer runs", within: .seconds(4)) { elapsedSeconds >= 2 }
        test.check("level arrives", meter.loudness > 0)
        await test.snapshot(Self.bar(services), as: "bar-recording")
        togglePause()
        await test.snapshot(Self.bar(services), as: "bar-paused")
        if let panel = services.controlBar.panel {
            test.check("the bar has the commands", await test.click("More recording commands", in: panel))
            let popup = panel.childWindows?.first
            test.check("they open in a popup", popup != nil)
            if let popup, let view = popup.contentView {
                await test.snapshot(view, as: "commands")
                test.check("discard from the bar", await test.click("Discard Recording…", in: popup))
                test.check("asks first", dialog.panel.isVisible && isRecording)
                dialog.press("Keep Recording")
            }
        }
        togglePause()
        clicks.showRing(at: CGPoint(x: 200, y: 200))
        confirmDiscard()
        test.check("discard asks first", dialog.panel.isVisible && phase == .recording)
        if let view = dialog.panel.contentView { await test.snapshot(view, as: "discard") }
        dialog.press("Keep Recording")
        stopRecording()
        await test.check("recording stops", within: .seconds(10)) { phase == .notRecording }
        guard let file = lastRecording else { return test.check("a file", false) }
        await testRoomForReview(test, services)
        let tracks = try await AVURLAsset(url: file.url).load(.tracks)
        test.check("file has picture and sound", Set(tracks.map(\.mediaType)) == [.video, .audio])
        test.check("file is in the sandbox", file.url.path.hasPrefix(folder.path))
        test.check("no frames lost", file.statistics.framesDropped == 0, "\(file.statistics.framesDropped)")
        try await testReview(test, services, of: file)
        await test.check("then the bubble comes back", within: .seconds(10)) { services.camera.bubble.isShown }
        services.camera.turnOff()
        test.check("screenshot", await captureScreenshot() != nil)
        if let view = notices.panel.contentView { await test.snapshot(view, as: "screenshot-notice") }
        notices.removeAll()
    }

    /// Looks for a new recording in the library and its review window, then removes both, as the test of the library
    /// starts with an empty one.
    func testReview(
        _ test: SelfTest,
        _ services: AppServices,
        of file: FinishedRecording,
        savesPicture: Bool = true
    ) async throws {
        let library = services.library
        let path = file.url.resolvingSymlinksInPath().path
        var item: RecordingItem? {
            library.store?.recordings.first { $0.url.resolvingSymlinksInPath().path == path && !$0.isMissing }
        }
        await test.check("the file is in the library", within: .seconds(10)) { item != nil }
        guard let item else { return }
        await test.check("its review window opens") { library.reviews[item.id]?.window.isVisible == true }
        guard let review = library.reviews[item.id] else { return }
        test.check("only that one", library.reviews.count == 1)
        test.check("with the whole recording", abs(item.duration - file.duration) < 0.2, "\(item.duration)")
        await test.check("and shows its pictures", within: .seconds(10)) {
            review.model.frames.count == ReviewModel.frameCount
        }
        if savesPicture, let view = review.window.contentView?.superview { await test.snapshot(view, as: "review") }
        review.window.close()
        await test.check("the review window closes") { library.reviews.isEmpty }
        try library.store?.delete(item)
        if let sandbox = services.configuration.sandboxFolder {
            try FileManager.default.removeItem(at: sandbox.appending(path: "Trash"))
        }
    }

    private func testMessages(_ test: SelfTest) async {
        for problem in [RecordingProblem.microphoneSilent, .lowDiskSpace(freeBytes: 412_000_000)] {
            notices.post(problem.notice)
        }
        if let view = notices.panel.contentView { await test.snapshot(view, as: "notices") }
        notices.removeAll()
        test.check("notices go away", !notices.panel.isVisible)
    }

    // MARK: What is in the video

    /// Records a small backdrop window with other windows on it, and looks for each of them in the file.
    private func testVisibility(_ test: SelfTest, _ services: AppServices) async throws {
        guard let display = targets.displays.first else { return test.check("a display", false) }
        settings.countdown = .off
        settings.showsCursor = false
        settings.highlightsClicks = true

        // Everything recorded lies within this window, so the user's screen never gets into the file.
        let area = CGRect(x: 120, y: 160, width: 800, height: 480)
        let backdrop = Self.backdrop(frame: display.appKitRect(of: area.insetBy(dx: -6, dy: -6)))
        func spot(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            display.appKitRect(of: CGRect(x: x, y: y, width: 0, height: 0)).origin
        }
        // Like every window of Chalkcast, it would be left out of the video, and the user's screen recorded instead.
        recordedWindows.add(backdrop)
        backdrop.orderFrontRegardless()
        let barOrigin = services.controlBar.panel?.frame.origin
        defer {
            backdrop.close()
            services.annotation.clear()
            services.annotation.setMode(.idle)
            if let barOrigin { services.controlBar.panel?.setFrameOrigin(barOrigin) }
        }
        services.controlBar.panel?.setFrameOrigin(spot(330, 280))
        guard try await isCovered(area, on: display, by: backdrop) else {
            return test.check("the backdrop covers the user's screen", false)
        }
        test.check("control bar is on the backdrop", services.controlBar.panel?.isVisible == true)
        services.annotation.pick(.pen)
        services.annotation.pick(.palette(0))
        services.annotation.pickWidth(3)
        let overlay = services.annotation.surfaces[display.uuid]?.panel
        if let overlay {
            let line = stride(from: CGFloat(160), through: 290, by: 10).map {
                overlay.convertPoint(fromScreen: spot($0, 230))
            }
            await test.drag(line, in: overlay)
        }
        test.check("drew on the overlay", overlay != nil)
        services.annotation.setMode(.pointer)
        targets.choose(SavedRegion(displayUUID: display.uuid, rect: area))
        try await Task.sleep(for: .milliseconds(300))

        let camera = services.camera
        let (placements, size, height) = (
            settings.bubblePlacements, settings.bubbleSize, settings.bubbleCustomHeight
        )
        // Goes by the recorded area while recording.
        let (center, screen) = (spot(190, 355), display.appKitRect(of: area))
        settings.bubblePlacements = [
            BubblePlacement(
                displayUUID: display.uuid,
                center: CGPoint(
                    x: (center.x - screen.minX) / screen.width,
                    y: (center.y - screen.minY) / screen.height
                ),
                corner: nil,
                size: size,
                customHeight: 120
            )
        ]
        defer {
            camera.turnOff()
            settings.bubblePlacements = placements
            settings.bubbleSize = size
            settings.bubbleCustomHeight = height
        }

        startRecording()
        await test.check("real recording starts", within: .seconds(8)) { phase == .recording }
        guard phase == .recording else { return cancelStart() }
        test.check("microphone stays off", !recordsMicrophone)
        try await Task.sleep(for: .seconds(1))
        // None of these was on screen before in this process: the hardest case for keeping them out of every frame.
        notices.post(RecordingProblem.microphoneSilent.notice)
        notices.panel.setFrameTopLeftPoint(spot(396, 428))
        countdown.panel.setContent(Color.green.frame(width: 160, height: 120))
        countdown.panel.setFrameOrigin(spot(680, 560))
        countdown.panel.orderFrontRegardless()
        if let panel = services.controlBar.panel { _ = await test.click("More recording commands", in: panel) }
        let popup = services.controlBar.panel?.childWindows?.first
        for window in [services.controlBar.panel, popup, notices.panel, countdown.panel] {
            test.check("on screen: \(window?.title ?? "missing")", window?.isVisible == true && window?.alphaValue == 1)
        }
        // The real bubble with a generated picture, switched on while recording.
        camera.toggle()
        await test.check("the camera bubble appears", within: .seconds(10)) {
            camera.status == .running && camera.bubble.isShown && camera.pipeline.statistics.deliveredFrames > 0
        }

        let owner = RecordingPanel(.floating, title: "Self-Test Tooltip")
        defer { owner.close() }
        owner.contentView = Self.colored(red: 1, green: 0, blue: 1)
        owner.setFrame(CGRect(origin: spot(560, 400), size: CGSize(width: 50, height: 40)), display: true)
        owner.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(200))
        let toolTip = await Self.showToolTip(in: owner)
        toolTip?.setFrameTopLeftPoint(spot(560, 330))
        if toolTip != nil {
            test.check("on screen: a tooltip", toolTip?.isVisible == true)
        } else {
            test.skip("a tooltip is in no frame", "AppKit did not show one")
        }
        let menu = TestMenu()
        var menuSightings = 0
        for _ in 0..<4 {
            // Something else on this Mac may have closed it.
            if !Self.isMenuOnScreen(over: area) { menu.open(at: spot(300, 310)) }
            clicks.showRing(at: spot(240, 540))
            try await Task.sleep(for: .milliseconds(500))
            if Self.isMenuOnScreen(over: area) { menuSightings += 1 }
        }
        test.check("on screen: a menu", menuSightings >= 2, "seen \(menuSightings) of 4 times")
        let picture = try await environment.takePicture(
            .region(display.id, area),
            Array(recordedWindows.windowIDs)
        )
        menu.close()
        toolTip?.orderOut(nil)
        countdown.panel.orderOut(nil)
        stopRecording()
        await test.check("real recording stops", within: .seconds(10)) { phase == .notRecording }
        notices.removeAll()
        guard let file = lastRecording else { return test.check("a file", false) }

        let frames = try await VideoProbe.frames(of: file.url)
        // What a screenshot shows goes through the same checks.
        let all = frames + [VideoProbe.Frame(picture)].compactMap(\.self)
        func share(_ rect: CGRect, _ matches: (VideoProbe.Color) -> Bool) -> [Double] {
            let local = rect.offsetBy(dx: -area.minX, dy: -area.minY)
            return all.map { frame in
                let scale = CGFloat(frame.image.width) / area.width
                return frame.share(of: local.applying(.init(scaleX: scale, y: scale)), matches)
            }
        }
        let isBackdrop: (VideoProbe.Color) -> Bool = { $0.isNear(red: 0.5, green: 0.5, blue: 0.5) }
        // Nothing of ours is ever in this corner. Another program's window here says nothing about Chalkcast, and may
        // be private, so no picture is kept.
        let covered = share(CGRect(x: 860, y: 580, width: 50, height: 50), isBackdrop).count { $0 < 0.99 }
        test.check("no other program covered the test area", covered == 0, "\(covered) of \(all.count) frames")
        guard covered == 0 else { return try await testReview(test, services, of: file, savesPicture: false) }
        let barRect = CGRect(x: 320, y: 215, width: 590, height: 80)
        let popupRect = CGRect(x: 350, y: 165, width: 220, height: 66)
        let noticeRect = CGRect(x: 400, y: 400, width: 360, height: 140)
        let countdownRect = CGRect(x: 680, y: 430, width: 160, height: 130)
        let drawingRect = CGRect(x: 180, y: 227, width: 90, height: 6)
        let ringRect = CGRect(x: 200, y: 500, width: 80, height: 80)
        func worst(_ values: [Double]) -> Double { values.min() ?? 0 }
        test.check("enough frames", frames.count > 60 && all.count == frames.count + 1, "\(frames.count)")
        let drawingShare = worst(share(drawingRect) { $0.red > 0.6 && $0.green < 0.4 })
        test.check("a drawing is in every frame", drawingShare > 0.95, "\(drawingShare)")
        let ringFrames = share(ringRect) { $0.red > 0.6 && $0.green > 0.5 && $0.blue < 0.45 }.count { $0 > 0.05 }
        test.check("click rings are in the video", ringFrames >= 8, "\(ringFrames) frames")
        // The blue shirt of the generated person.
        let shirtRect = CGRect(x: 170, y: 388, width: 40, height: 14)
        let bubbleShares = share(shirtRect) { $0.blue > 0.4 && $0.red < 0.3 }
        let withoutBubble = bubbleShares.drop { $0 < 0.9 }.count { $0 < 0.9 }
        test.check(
            "a bubble switched on while recording stays in the video",
            bubbleShares.count { $0 >= 0.9 } > 40 && withoutBubble == 0,
            "in \(bubbleShares.count { $0 >= 0.9 }) of \(bubbleShares.count) frames, missing later in \(withoutBubble)"
        )
        for (name, rect) in [
            ("menu", CGRect(x: 300, y: 310, width: 80, height: 60)),
            ("tooltip", CGRect(x: 560, y: 330, width: 50, height: 70)),
            ("control bar", barRect), ("popup", popupRect), ("notice", noticeRect), ("countdown", countdownRect),
        ] {
            if name == "tooltip", toolTip == nil { continue }
            let values = share(rect, isBackdrop)
            let visible = values.count { $0 < 0.99 }
            test.check("\(name) is in no frame", visible == 0, "visible in \(visible) of \(values.count)")
        }
        test.save(frames[frames.count * 3 / 4].image, as: "video-frame")
        try await testReview(test, services, of: file)
    }

    /// Takes a picture that is not kept, with only the backdrop of all Chalkcast's windows.
    func isCovered(_ area: CGRect, on display: RecordableDisplay, by backdrop: NSWindow) async throws -> Bool {
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(200))
            let target = CaptureTarget.region(display.id, area)
            let picture = try await environment.takePicture(target, [CGWindowID(backdrop.windowNumber)])
            let frame = VideoProbe.Frame(picture)
            let whole = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
            let share = frame?.share(of: whole) { $0.isNear(red: 0.5, green: 0.5, blue: 0.5) } ?? 0
            if share > 0.999 { return true }
        }
        return false
    }

    static func backdrop(frame: CGRect) -> NSWindow {
        let level = NSWindow.Level(rawValue: NSWindow.Level.drawingOverlay.rawValue - 1)
        let panel = RecordingPanel(.clickThrough, title: "Self-Test", level: level)
        panel.contentView = colored(red: 0.5, green: 0.5, blue: 0.5)
        panel.setFrame(frame, display: true)
        return panel
    }

    static func colored(red: CGFloat, green: CGFloat, blue: CGFloat) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        return view
    }

    /// Makes AppKit show a real tooltip. It does not always do so at once, for example after a click.
    private static func showToolTip(in window: NSWindow) async -> NSWindow? {
        for _ in 0..<6 {
            rest(on: window)
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(50))
                if let found = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("ToolTip") }) {
                    return found
                }
            }
        }
        return nil
    }

    /// Tells AppKit's tooltips that the pointer rests on `window`.
    private static func rest(on window: NSWindow) {
        guard let view = window.contentView else { return }
        view.toolTip = nil
        view.toolTip = "A tooltip"
        for area in view.trackingAreas {
            let event = NSEvent.enterExitEvent(
                with: .mouseEntered,
                location: CGPoint(x: 20, y: 20),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                userData: nil
            )
            _ = (area.owner as? NSObject)?.perform(#selector(NSResponder.mouseEntered(with:)), with: event)
        }
    }

    private static func isMenuOnScreen(over area: CGRect) -> Bool {
        let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { window in
            guard window[kCGWindowOwnerPID as String] as? Int32 == ProcessInfo.processInfo.processIdentifier,
                window[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.popUpMenuWindow)),
                let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { return false }
            return frame.intersects(area)
        }
    }
}

/// A real menu that closes itself whatever happens to the test.
@MainActor
private final class TestMenu {
    private let menu = NSMenu()

    init() {
        for title in ["First", "Second", "Third"] { menu.addItem(withTitle: title, action: nil, keyEquivalent: "") }
    }

    func open(at point: CGPoint) {
        // Not from the caller's task: the main queue would stand still until the menu closes.
        RunLoop.main.perform { MainActor.assumeIsolated { _ = self.menu.popUp(positioning: nil, at: point, in: nil) } }
        Task {
            try? await Task.sleep(for: .seconds(4))
            close()
        }
    }

    func close() { menu.cancelTracking() }
}

/// Reads colors from the frames of a movie.
enum VideoProbe {
    struct Color {
        var red: Double
        var green: Double
        var blue: Double

        func isNear(red: Double, green: Double, blue: Double) -> Bool {
            abs(self.red - red) < 0.08 && abs(self.green - green) < 0.08 && abs(self.blue - blue) < 0.08
        }
    }

    struct Frame {
        let image: CGImage
        private let pixels: [UInt8]

        init?(_ image: CGImage) {
            let (width, height) = (image.width, image.height)
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
                context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return context != nil
            }
            guard drawn else { return nil }
            self.image = image
            self.pixels = pixels
        }

        /// The part of `rect` (origin at the top left) whose pixels match.
        func share(of rect: CGRect, _ matches: (Color) -> Bool) -> Double {
            let area = rect.integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            var (found, all) = (0, 0)
            for y in stride(from: Int(area.minY), to: Int(area.maxY), by: 2) {
                for x in stride(from: Int(area.minX), to: Int(area.maxX), by: 2) {
                    let index = (y * image.width + x) * 4
                    let color = Color(
                        red: Double(pixels[index]) / 255,
                        green: Double(pixels[index + 1]) / 255,
                        blue: Double(pixels[index + 2]) / 255
                    )
                    all += 1
                    if matches(color) { found += 1 }
                }
            }
            return all == 0 ? 0 : Double(found) / Double(all)
        }
    }

    /// Every frame, in order.
    static func frames(of url: URL) async throws -> [Frame] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var frames: [Frame] = []
        var time = CMTime.zero
        while time < duration {
            if let image = try? await generator.image(at: time).image, let frame = Frame(image) { frames.append(frame) }
            time = time + CMTime(value: 1, timescale: 30)
        }
        return frames
    }
}

extension OnboardingController {
    func runSelfTest(_ test: SelfTest) async throws {
        guard let services else { return }
        show()
        test.check("window opens", window?.isVisible == true)
        for step in Step.allCases {
            self.step = step
            if let view = window?.contentView { await test.snapshot(view, as: "\(step)") }
        }
        finish()
        test.check("window closes", window == nil)
        // How the steps look before and after a refusal, with permissions of their own.
        for (name, answer) in [("not-asked", SystemAuthorization.notDetermined), ("refused", .denied)] {
            let provider = SandboxPermissionProvider(usesRealScreen: false)
            for permission in Permission.allCases { provider.authorizations[permission] = answer }
            let other = AppServices(configuration: services.configuration, permissionProvider: provider)
            for step in Step.allCases where step.permission != nil {
                other.onboarding.step = step
                await test.snapshot(
                    OnboardingView(onboarding: other.onboarding, services: other),
                    as: "\(step)-\(name)"
                )
            }
        }
    }
}
