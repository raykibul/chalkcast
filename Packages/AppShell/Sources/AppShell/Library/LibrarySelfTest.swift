import AVFoundation
import AppKit
import LibraryKit
import Synchronization

extension LibraryCoordinator {
    func selfTest(_ test: SelfTest) async throws {
        guard let store, let sandbox = configuration.sandboxFolder else {
            return test.check("has a library in the sandbox", false)
        }
        test.check("database opens", !problems.contains(.databaseUnavailable))
        await waitForScan()

        try await testLibraryWindow(test, store: store)
        try await testReview(test, store: store, sandbox: sandbox)
        await testClosedWindowsAreReleased(test, store: store)
        try await testLongRecording(test, store: store, sandbox: sandbox)
        try await testMissingAndDelete(test, store: store, sandbox: sandbox)
        test.check("every window is closed", reviews.isEmpty && libraryWindow == nil)
    }

    private func testLibraryWindow(_ test: SelfTest, store: LibraryStore) async throws {
        showLibrary()
        guard let window = libraryWindow?.window else { return test.check("library window opens", false) }
        let hasKeyboard = await canUseKeyboard(window, test)
        test.check(
            "library window is kept out of recordings",
            services?.recordedWindows.windowIDs.contains(CGWindowID(window.windowNumber)) == false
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
        if hasKeyboard { test.key("a", modifiers: .command, in: window) } else { grid.selectAll(nil) }
        await test.check("every recording can be selected") { grid.selectionIndexPaths.count == lessons.count }
        let writer = grid.delegate?.collectionView?(grid, pasteboardWriterForItemAt: IndexPath(item: 0, section: 0))
        test.check("a dragged recording carries its file", (writer as? NSURL)?.isFileURL == true)
        grid.deselectAll(nil)
        let second: Set = [IndexPath(item: 1, section: 0)]
        grid.selectItems(at: second, scrollPosition: [])
        grid.delegate?.collectionView?(grid, didSelectItemsAt: second)
        await test.snapshot(window.frameView, as: "library")

        test.key("\r", code: 36, in: window)
        guard let editor = window.firstResponder as? NSTextView else {
            return test.check("Return edits the title", false)
        }
        test.key("a", modifiers: .command, in: window)
        test.check("⌘A selects the text of a title", editor.selectedRange().length == editor.string.utf16.count)
        for letter in "Cafe words" { test.key(String(letter), in: window) }
        await test.snapshot(window.frameView, as: "renaming")
        test.key("\r", code: 36, in: window)
        await test.check("typing renames the recording and its file") {
            store.recordings.contains { $0.title == "Cafe words" && $0.url.lastPathComponent.contains("Cafe words") }
        }

        test.key("f", modifiers: .command, in: window)
        await test.check("⌘F goes to the search field") { window.firstResponder is NSTextView }
        for letter in "cafe" { test.key(String(letter), in: window) }
        await test.check("searching filters the grid") { grid.numberOfItems(inSection: 0) == 1 }
        await test.snapshot(window.frameView, as: "search")
        for _ in 0..<4 { test.key(.delete, in: window) }
        await test.check("clearing the search shows everything") { grid.numberOfItems(inSection: 0) == lessons.count }

        let pasteboard = NSPasteboard.withUniqueName()
        await copyFiles(store.recordings.prefix(2).map(\.id), to: pasteboard, on: window)
        let copied = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        test.check("copies files to the clipboard", copied?.count == 2)
        pasteboard.releaseGlobally()

        test.key("w", modifiers: .command, in: window)
        await test.check("⌘W closes the window") { libraryWindow == nil }
    }

    private func testReview(_ test: SelfTest, store: LibraryStore, sandbox: URL) async throws {
        let file = store.folder.appending(path: "2026-12-17 09.00 – Lesson.mp4")
        try await SampleMovie(title: "Equations", seconds: 20, keyframeInterval: 5).write(to: file)
        await recordingFinished(at: file).value
        guard let review = reviews.values.first else { return test.check("review window opens", false) }
        let (model, window) = (review.model, review.window)
        await test.check("strip is filled", within: .seconds(10)) { model.frames.count == ReviewModel.frameCount }
        let layer = window.contentView?.firstDescendant(PlayerLayerView.self)?.playerLayer
        await test.check("the first picture shows", within: .seconds(5)) { layer?.isReadyForDisplay == true }
        await test.snapshot(window.frameView, as: "review")

        if await canUseKeyboard(window, test) {
            await test.check("a new recording is ready to be named") {
                (window.firstResponder as? NSTextView)?.string == "Lesson"
            }
            for letter in "Algebra" { test.key(String(letter), in: window) }
            test.key("a", modifiers: .command, in: window)
            for letter in "Equations" { test.key(String(letter), in: window) }
        } else {
            model.titleDraft = "Equations"
        }
        // Without Return, as when Done or Quit is clicked right after typing.
        test.check("a typed title does not keep the window open", await review.mayClose())
        await test.check("a new title renames the file") {
            item(model.id)?.url.lastPathComponent == "2026-12-17 09.00 – Equations.mp4"
        }
        test.check("the menu offers the standard Edit commands", missingMenuShortcuts().isEmpty, missingMenuShortcuts())

        guard let timeline = window.contentView?.firstDescendant(TrimTimelineView.self) else {
            return test.check("timeline is shown", false)
        }
        window.makeFirstResponder(timeline)
        test.key(" ", in: window)
        await test.check("Space plays") { model.isPlaying && model.currentTime > 0.3 }
        await test.screenshot(as: "playing", of: window.screen)
        test.key(" ", in: window)
        await test.check("Space pauses") { !model.isPlaying }

        // From the handle to 40 % of the strip, which is at 8 of 20 seconds.
        await test.drag(timeline.startHandle, to: 0.4, of: timeline, in: window)
        await test.check("a dragged handle sets the start") { abs(model.trim.start - 8) < 0.1 }
        test.check("the clicked handle has the focus", window.firstResponder === timeline.startHandle)
        let dragged = model.trim.start
        test.key(.rightArrow, in: window)
        test.check("an arrow key moves it by 0.1 s", abs(model.trim.start - dragged - 0.1) < 0.001)
        window.makeFirstResponder(timeline.endHandle)
        for _ in 0..<4 { test.key(.leftArrow, .shift, in: window) }
        test.check("Shift and arrow move by a second", abs(model.trim.end - 16) < 0.001, "\(model.trim.end)")
        let plan = await model.settledPlan()
        test.check("a quick cut starts at the keyframe before", abs((plan?.keptRange.start.seconds ?? 0) - 5) < 0.01)
        await test.snapshot(window.frameView, as: "trim")
        let frame = window.frame
        test.check(
            "the window keeps its minimum size",
            window.contentMinSize.width >= 600,
            "\(window.contentMinSize)"
        )
        window.setContentSize(CGSize(width: 620, height: 460))
        await test.snapshot(window.frameView, as: "trim-narrow")
        window.setFrame(frame, display: true)
        model.setExact(true)
        _ = await model.settledPlan()
        await test.snapshot(window.frameView, as: "trim-exact")
        model.setExact(false)

        test.check("an unsaved trim can't be dragged out", !mayDrag([model.id]))
        await test.check("which is explained first") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet {
            await test.snapshot(sheet.frameView, as: "drag-question", isOpaque: true)
        }
        window.answerSheet(2)
        await test.check("the question goes away") { !review.isAsking }

        test.key("s", modifiers: .command, in: window)
        await test.check("saving a trim asks first") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet {
            test.check(
                "the question is kept out of recordings",
                services?.recordedWindows.windowIDs.contains(CGWindowID(sheet.windowNumber)) == false
            )
            await test.snapshot(sheet.frameView, as: "trim-question", isOpaque: true)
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
        review.askForDestination = { _, _ in export }
        _ = await review.export(.hd720)
        test.check("exports", model.exported == export && FileManager.default.fileExists(atPath: export.path))
        await test.snapshot(window.frameView, as: "exported")

        model.moveTrimStart(to: 3)
        showLibrary()
        services?.quit()
        await test.check("quitting asks about an unsaved trim") { window.attachedSheet != nil }
        test.check("the question comes to the front", isInFront(window))
        await test.snapshot(window.attachedSheet?.frameView ?? window.frameView, as: "quit-question", isOpaque: true)
        showLibrary()
        test.check("another window can cover the question", !isInFront(window))
        services?.quit()
        test.check("quitting again brings the question back", isInFront(window))
        window.answerSheet(1)
        libraryWindow?.window.close()
        try await Task.sleep(for: .milliseconds(300))
        test.check("Cancel keeps the window open", window.isVisible)
        test.key("w", modifiers: .command, in: window)
        await test.check("closing asks about an unsaved trim") { window.attachedSheet != nil }
        window.answerSheet(2)
        await test.check("the review window closes") { reviews.isEmpty }
    }

    /// Whether the window is above the library window.
    private func isInFront(_ window: NSWindow) -> Bool {
        guard let library = libraryWindow?.window else { return false }
        let order = NSApp.orderedWindows
        guard let own = order.firstIndex(of: window), let other = order.firstIndex(of: library) else { return false }
        return own < other
    }

    private final class Closed {
        weak var review: ReviewController?
        weak var model: ReviewModel?
        weak var player: AVPlayer?
    }

    private func openAndClose(_ id: UUID) async -> Closed {
        let closed = Closed()
        review(id)
        closed.review = reviews[id]
        closed.model = reviews[id]?.model
        closed.player = reviews[id]?.model.player
        // Long enough for the toolbar to be made.
        try? await Task.sleep(for: .milliseconds(300))
        reviews[id]?.window.close()
        return closed
    }

    private func testClosedWindowsAreReleased(_ test: SelfTest, store: LibraryStore) async {
        guard let id = store.recordings.first(where: { !$0.isMissing })?.id else { return }
        for _ in 0..<3 {
            let closed = await openAndClose(id)
            await test.check("a closed review window is released", within: .seconds(5)) {
                closed.review == nil && closed.model == nil && closed.player == nil
            }
        }
    }

    /// macOS decides whether an app may come to the front, and may refuse while nobody is using the Mac. Steps that
    /// need the key window then take another way, and the report says so.
    private func canUseKeyboard(_ window: NSWindow, _ test: SelfTest) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !window.isKeyWindow, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        if !window.isKeyWindow { test.skip("typing in “\(window.title)”", "the app was not activated") }
        return window.isKeyWindow
    }

    /// Which of ⌘X ⌘C ⌘V ⌘A ⌘Z the main menu lacks.
    private func missingMenuShortcuts() -> String {
        func keys(_ menu: NSMenu) -> [String] {
            menu.items.flatMap { item in
                (item.keyEquivalentModifierMask == .command ? [item.keyEquivalent] : [])
                    + (item.submenu.map(keys) ?? [])
            }
        }
        let present = NSApp.mainMenu.map(keys) ?? []
        return ["x", "c", "v", "a", "z"].filter { !present.contains($0) }.joined(separator: " ")
    }

    private func testLongRecording(_ test: SelfTest, store: LibraryStore, sandbox: URL) async throws {
        let file = store.folder.appending(path: "2026-12-17 10.00 – One hour.mp4")
        try await SampleMovie(title: "One hour", seconds: 3600, frameRate: 1, keyframeInterval: 10).write(to: file)
        let clock = ContinuousClock()
        let monitor = MainThreadMonitor()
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
        // Includes making the window. Generous, as other programs may keep the Mac busy.
        test.check("the main thread stays free", monitor.longestWait < 0.5, "\(Int(monitor.longestWait * 1000)) ms")
        monitor.stop()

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
        guard let grid = window.contentView?.firstDescendant(RecordingCollectionView.self) else { return }
        let paths =
            Set(store.recordings.indices.filter { doomed.contains(store.recordings[$0].id) }.map { [0, $0] })
            as Set<IndexPath>
        window.makeFirstResponder(grid)
        grid.selectItems(at: paths, scrollPosition: [])
        test.key("o", modifiers: .command, in: window)
        await test.check("⌘O opens the selected recordings") { reviews.count == 2 }
        window.makeFirstResponder(grid)
        test.key(.delete, .command, in: window)
        await test.check("deleting asks first") { window.attachedSheet != nil }
        if let sheet = window.attachedSheet {
            await test.snapshot(sheet.frameView, as: "delete-question", isOpaque: true)
        }
        window.answerSheet(0)
        await test.check("deleted recordings leave the list") { store.recordings.count == count - 2 }
        await test.check("their review windows close") { reviews.isEmpty }
        let trash = try FileManager.default.contentsOfDirectory(atPath: sandbox.appending(path: "Trash").path)
        test.check("the test uses its own trash", trash.count == 2)
        if let id = store.recordings.first(where: { !$0.isMissing })?.id {
            review(id)
            let deletion = Task { await reviews[id]?.delete() }
            await test.check("deleting in the review window asks first") {
                reviews[id]?.window.attachedSheet != nil
            }
            reviews[id]?.window.answerSheet(0)
            await deletion.value
            await test.check("it deletes the recording and closes") { item(id) == nil && reviews.isEmpty }
        }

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
}

extension SelfTest {
    fileprivate func key(_ key: NSEvent.SpecialKey, _ modifiers: NSEvent.ModifierFlags = [], in window: NSWindow) {
        self.key(
            String(key.unicodeScalar),
            modifiers: key == .delete ? modifiers : modifiers.union([.function, .numericPad]),
            in: window
        )
    }

    fileprivate func drag(_ handle: NSView, to fraction: CGFloat, of timeline: TrimTimelineView, in window: NSWindow)
        async
    {
        // One point inside the handle; its grip keeps this offset.
        let start = handle.convert(CGPoint(x: handle.bounds.maxX - 1, y: handle.bounds.midY), to: nil)
        let strip = TimelineGeometry(width: timeline.bounds.width, duration: 1)
        let end = timeline.convert(CGPoint(x: strip.x(of: fraction) - 1, y: timeline.bounds.midY), to: nil)
        await drag([start, CGPoint(x: (start.x + end.x) / 2, y: start.y), end], in: window)
    }
}

extension NSView {
    func firstDescendant<Found: NSView>(_ type: Found.Type) -> Found? {
        for view in subviews {
            if let found = view as? Found ?? view.firstDescendant(type) { return found }
        }
        return nil
    }
}
