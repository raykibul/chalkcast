import AppKit
import LibraryKit
import SwiftUI
import Synchronization

extension LibraryCoordinator {
    func selfTest(_ test: SelfTest) async throws {
        guard let store, let sandbox = services.configuration.sandboxFolder else {
            return test.check("has a library in the sandbox", false)
        }
        let monitor = MainThreadMonitor()
        test.check("database opens", !problems.contains(.databaseUnavailable))
        await waitForScan()

        try await testLibraryWindow(test, store: store)
        try await testReview(test, store: store, sandbox: sandbox)
        try await testLongRecording(test, store: store, sandbox: sandbox)
        try await testMissingAndDelete(test, store: store, sandbox: sandbox)
        await test.snapshot(GeneralSettingsPane(services: services).frame(width: 520), as: "settings")
        // Generous, as other programs may keep the Mac busy; a blocked file operation takes far longer.
        test.check("main thread stays free", monitor.longestWait < 0.5, "\(Int(monitor.longestWait * 1000)) ms")
        monitor.stop()
        test.check("every window is closed", reviews.isEmpty && libraryWindow == nil)
    }

    private func testLibraryWindow(_ test: SelfTest, store: LibraryStore) async throws {
        showLibrary()
        guard let window = libraryWindow?.window else { return test.check("library window opens", false) }
        await test.check("library window is key") { window.isKeyWindow }
        test.check(
            "library window is kept out of recordings",
            services.captureExclusions.windowIDs.contains(CGWindowID(window.windowNumber))
        )
        await test.snapshot(window.frameView, as: "empty")

        let lessons = [
            ("2026-12-14 09.30", "Fractions", 3.0), ("2026-12-14 11.05", "Photosynthesis", 2.0),
            ("2026-12-15 08.15", "The Water Cycle and Why It Rains More in the Mountains", 4.0),
            ("2026-12-15 13.40", "Café vocabulary", 2.0), ("2026-12-16 10.00", "Pythagoras", 3.0),
        ]
        for (date, title, seconds) in lessons {
            let file = store.folder.appending(path: "\(date) – \(title).mp4")
            try await SampleMovie(title: title, seconds: seconds).write(to: file)
        }
        // What AppKit reports when the user comes back to the window.
        libraryWindow?.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification))
        await test.check("coming to the front finds new files") { store.recordings.count == lessons.count }
        await test.check("thumbnails are made", within: .seconds(10)) {
            store.recordings.allSatisfy { $0.thumbnailPath != nil }
        }
        guard let grid = window.contentView?.firstDescendant(RecordingCollectionView.self) else {
            return test.check("grid is shown", false)
        }
        window.makeFirstResponder(grid)
        window.send(key: "a", .command)
        await test.check("⌘A selects every recording") { grid.selectionIndexPaths.count == lessons.count }
        let writer = grid.delegate?.collectionView?(grid, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0))
        test.check("a dragged recording carries its file", (writer as? NSURL)?.isFileURL == true)
        grid.deselectAll(nil)
        let second: Set = [IndexPath(item: 1, section: 0)]
        grid.selectItems(at: second, scrollPosition: [])
        grid.delegate?.collectionView?(grid, didSelectItemsAt: second)
        await test.snapshot(window.frameView, as: "library")

        window.send(key: "\r")
        guard let editor = window.firstResponder as? NSTextView else {
            return test.check("Return edits the title", false)
        }
        window.send(key: "a", .command)
        test.check("⌘A selects the text of a title", editor.selectedRange().length == editor.string.utf16.count)
        for letter in "Cafe words" { window.send(key: String(letter)) }
        await test.snapshot(window.frameView, as: "renaming")
        window.send(key: "\r")
        await test.check("typing renames the recording and its file") {
            store.recordings.contains { $0.title == "Cafe words" && $0.url.lastPathComponent.contains("Cafe words") }
        }

        let pasteboard = NSPasteboard.withUniqueName()
        copyFiles(store.recordings.prefix(2).map(\.id), to: pasteboard)
        let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        test.check("copies files to the clipboard", copied?.count == 2)
        pasteboard.releaseGlobally()

        window.send(key: "w", .command)
        await test.check("⌘W closes the window") { libraryWindow == nil }
        test.check("a closed window is forgotten", services.captureExclusions.windowIDs.isEmpty)
    }

    private func testReview(_ test: SelfTest, store: LibraryStore, sandbox: URL) async throws {
        let file = store.folder.appending(path: "2026-12-17 09.00 – Lesson.mp4")
        try await SampleMovie(title: "Equations", seconds: 20, keyframeInterval: 5).write(to: file)
        await recordingFinished(at: file).value
        guard let review = reviews.values.first else { return test.check("review window opens", false) }
        let (model, window) = (review.model, review.window)
        await test.check("review window is key") { window.isKeyWindow }
        await test.check("strip is filled", within: .seconds(10)) { model.frames.count == ReviewModel.frameCount }
        let layer = window.contentView?.firstDescendant(PlayerLayerView.self)?.playerLayer
        await test.check("the first picture shows", within: .seconds(5)) { layer?.isReadyForDisplay == true }
        await test.snapshot(window.frameView, as: "review")

        test.check("a new recording is ready to be named", (window.firstResponder as? NSTextView)?.string == "Lesson")
        window.send(key: "a", .command)
        for letter in "Algebra" { window.send(key: String(letter)) }
        window.send(key: "z", .command)
        window.send(key: "a", .command)
        for letter in "Equations" { window.send(key: String(letter)) }
        window.send(key: "\r")
        await test.check("typing a title renames the file") {
            item(model.id)?.url.lastPathComponent == "2026-12-17 09.00 – Equations.mp4"
        }
        test.check("the menu offers the standard Edit commands", missingMenuShortcuts().isEmpty, missingMenuShortcuts())

        guard let timeline = window.contentView?.firstDescendant(TrimTimelineView.self) else {
            return test.check("timeline is shown", false)
        }
        window.makeFirstResponder(timeline)
        window.send(key: " ")
        await test.check("Space plays") { model.isPlaying && model.currentTime > 0.3 }
        window.send(key: " ")
        await test.check("Space pauses") { !model.isPlaying }

        // From the handle to 40 % of the strip, which is at 8 of 20 seconds.
        window.drag(timeline.startHandle, to: timeline, fraction: 0.4)
        await test.check("a dragged handle sets the start") { abs(model.trim.start - 8) < 0.1 }
        test.check("the clicked handle has the focus", window.firstResponder === timeline.startHandle)
        let dragged = model.trim.start
        window.send(key: .rightArrow)
        test.check("an arrow key moves it by 0.1 s", abs(model.trim.start - dragged - 0.1) < 0.001)
        window.makeFirstResponder(timeline.endHandle)
        for _ in 0..<4 { window.send(key: .leftArrow, .shift) }
        test.check("Shift and arrow move by a second", abs(model.trim.end - 16) < 0.001, "\(model.trim.end)")
        let plan = await model.settledPlan()
        test.check("a quick cut starts at the keyframe before", abs((plan?.keptRange.start.seconds ?? 0) - 5) < 0.01)
        await test.snapshot(window.frameView, as: "trim")
        model.setExact(true)
        _ = await model.settledPlan()
        await test.snapshot(window.frameView, as: "trim-exact")
        model.setExact(false)

        window.send(key: "s", .command)
        await test.check("saving a trim asks first") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet {
            test.check(
                "the question is kept out of recordings",
                services.captureExclusions.windowIDs.contains(CGWindowID(sheet.windowNumber))
            )
            await test.snapshot(sheet.frameView, as: "trim-question")
        }
        window.answerSheet(0)
        await test.check("trims to what was shown", within: .seconds(15)) {
            abs((item(model.id)?.duration ?? 0) - 11) < 0.2 && model.activity == nil && !model.trim.isTrimmed
        }

        let export = sandbox.appending(path: "Exports/Equations (720p).mp4")
        try FileManager.default.createDirectory(
            at: export.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        await review.export(.hd720, to: export)
        test.check("exports", model.exported == export && FileManager.default.fileExists(atPath: export.path))
        await test.snapshot(window.frameView, as: "exported")

        model.moveTrimStart(to: 3)
        services.quit()
        await test.check("quitting asks about an unsaved trim") { window.attachedSheet != nil }
        window.answerSheet(1)
        try await Task.sleep(for: .milliseconds(300))
        test.check("Cancel keeps the window open", window.isVisible)
        window.send(key: "w", .command)
        await test.check("closing asks about an unsaved trim") { window.attachedSheet != nil }
        window.answerSheet(2)
        await test.check("the review window closes") { reviews.isEmpty }
    }

    /// Which of ⌘X ⌘C ⌘V ⌘A ⌘Z ⌘W the main menu lacks; the windows then handle them themselves.
    private func missingMenuShortcuts() -> String {
        func keys(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item in
                (item.keyEquivalentModifierMask == .command ? [item.keyEquivalent] : [])
                    + (item.submenu.map(keys) ?? [])
            }
        }
        let present = NSApp.mainMenu.map(keys) ?? []
        return ["x", "c", "v", "a", "z", "w"].filter { !present.contains($0) }.joined(separator: " ")
    }

    private func testLongRecording(_ test: SelfTest, store: LibraryStore, sandbox: URL) async throws {
        let file = store.folder.appending(path: "2026-12-17 10.00 – One hour.mp4")
        try await SampleMovie(title: "One hour", seconds: 3600, frameRate: 2, keyframeInterval: 10).write(to: file)
        let clock = ContinuousClock()
        let began = clock.now
        await recordingFinished(at: file).value
        guard let review = reviews.values.first else { return test.check("long recording opens", false) }
        let layer = review.window.contentView?.firstDescendant(PlayerLayerView.self)?.playerLayer
        await test.check("an hour-long recording shows", within: .seconds(5)) { layer?.isReadyForDisplay == true }
        let opened = clock.now - began
        test.check("an hour-long recording opens quickly", opened < .seconds(2), "\(opened)")
        await test.check("its strip is filled", within: .seconds(15)) {
            review.model.frames.count == ReviewModel.frameCount
        }

        let exports = sandbox.appending(path: "Exports")
        let export = Task { await review.model.export(.hd1080, to: exports.appending(path: "Long.mp4")) }
        await test.check("export reports progress", within: .seconds(20)) {
            (review.model.activity?.progress ?? 0) > 0.01
        }
        await test.snapshot(review.window.frameView, as: "exporting")
        review.window.performClose(nil)
        await test.check("closing asks about a running export") { review.window.attachedSheet != nil }
        review.window.answerSheet(1)
        test.check("a stopped export is cancelled", await export.value == .cancelled)
        let left = try FileManager.default.contentsOfDirectory(atPath: exports.path)
        test.check("a stopped export leaves nothing", left == ["Equations (720p).mp4"], "\(left.count) files")
        await test.check("the window closes after stopping") { reviews.isEmpty }
    }

    private func testMissingAndDelete(_ test: SelfTest, store: LibraryStore, sandbox: URL) async throws {
        guard let lost = store.recordings.first(where: { $0.title == "Pythagoras" }) else { return }
        try FileManager.default.moveItem(at: lost.url, to: sandbox.appending(path: "moved away.mp4"))
        showLibrary()
        await test.check("a file that is gone is shown as missing") { lost.isMissing }
        guard let window = libraryWindow?.window else { return }
        await test.snapshot(window.frameView, as: "missing")
        review(lost.id)
        if let review = reviews[lost.id] {
            await test.snapshot(review.window.frameView, as: "review-missing")
            review.window.close()
        }

        let doomed = store.recordings.filter { !$0.isMissing }.prefix(2).map(\.id)
        let count = store.recordings.count
        let deletion = Task { await delete(Array(doomed), on: window) }
        await test.check("deleting asks first") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet { await test.snapshot(sheet.frameView, as: "delete-question") }
        window.answerSheet(0)
        await deletion.value
        test.check("deleted recordings leave the list", store.recordings.count == count - 2)
        let trash = try FileManager.default.contentsOfDirectory(atPath: sandbox.appending(path: "Trash").path)
        test.check("the test uses its own trash", trash.count == 2)

        let other = sandbox.appending(path: "Other Library")
        try await SampleMovie(title: "Elsewhere").write(to: other.appending(path: "Elsewhere.mp4"))
        await useFolder(other)
        test.check("another folder is used at once", store.recordings.contains { $0.title == "Elsewhere" })
        window.performClose(nil)
        await test.check("the library window closes") { libraryWindow == nil }
    }
}

/// Measures from another thread how long the main thread leaves work waiting.
private final class MainThreadMonitor: Sendable {
    private let longest = Mutex(0.0)
    private let isRunning = Mutex(true)

    var longestWait: TimeInterval { longest.withLock { $0 } }

    init() {
        Thread.detachNewThread { [weak self] in
            while self?.isRunning.withLock({ $0 }) == true {
                let sent = ContinuousClock.now
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let wait = (ContinuousClock.now - sent) / .seconds(1)
                self?.longest.withLock { $0 = max($0, wait) }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    func stop() { isRunning.withLock { $0 = false } }
}

extension NSWindow {
    /// The whole window with title bar and toolbar, for pictures.
    fileprivate var frameView: NSView { contentView?.superview ?? contentView ?? NSView() }

    fileprivate func answerSheet(_ button: Int) {
        guard let sheet = attachedSheet else { return }
        let first = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        endSheet(sheet, returnCode: .init(first + button))
    }

    /// Delivers a key to this app only, the way AppKit would.
    fileprivate func send(key: String, _ flags: NSEvent.ModifierFlags = []) {
        let codes: [String: UInt16] = ["\r": 36, " ": 49]
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: codes[key] ?? 0
            )
            if let event { NSApp.sendEvent(event) }
        }
    }

    fileprivate func send(key: NSEvent.SpecialKey, _ flags: NSEvent.ModifierFlags = []) {
        send(key: String(key.unicodeScalar), flags.union([.function, .numericPad]))
    }

    fileprivate func drag(_ handle: NSView, to timeline: TrimTimelineView, fraction: CGFloat) {
        let strip = TimelineGeometry(width: timeline.bounds.width, duration: 1)
        let y = timeline.bounds.midY
        let from = handle.convert(CGPoint(x: handle.bounds.maxX, y: handle.bounds.midY), to: nil)
        let to = timeline.convert(CGPoint(x: strip.x(of: fraction), y: y), to: nil)
        // One point inside the handle; the grip keeps this offset.
        let steps: [(NSEvent.EventType, CGFloat)] = [
            (.leftMouseDown, 0), (.leftMouseDragged, 0.5), (.leftMouseDragged, 1), (.leftMouseUp, 1),
        ]
        for (type, progress) in steps {
            let event = NSEvent.mouseEvent(
                with: type,
                location: CGPoint(x: from.x - 1 + (to.x - from.x) * progress, y: from.y),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
            if let event { sendEvent(event) }
        }
    }
}

extension NSView {
    fileprivate func firstDescendant<Found: NSView>(_ type: Found.Type) -> Found? {
        for view in subviews {
            if let found = view as? Found ?? view.firstDescendant(type) { return found }
        }
        return nil
    }
}
