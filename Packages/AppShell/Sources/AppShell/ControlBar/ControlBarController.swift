import AppKit
import PlatformKit
import SwiftUI

/// Owns the floating control bar panel (spec S2).
@MainActor
final class ControlBarController: FeatureCoordinator {
    private unowned let services: AppServices
    private(set) var panel: FloatingPanel?

    init(services: AppServices) { self.services = services }

    func start() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(place),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        observeChanges(of: self) {
            _ = $0.services.settings.showsControlBar
        } then: {
            $0.services.settings.showsControlBar ? $0.show() : $0.hide()
        }
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        hide()
    }

    private func show() {
        guard panel == nil else { return }
        let view = ControlBarView(
            services: services,
            onDrag: { [weak self] in self?.drag(to: $0) },
            onDragEnd: { [weak self] in self?.savePosition() },
            onResize: { [weak self] in self?.resize(to: $0) }
        )
        let panel = FloatingPanel(level: .controlBar, content: view)
        panel.title = "Chalkcast Controls"
        self.panel = panel
        place()
        panel.orderFrontRegardless()
        services.captureExclusions.add(panel)
    }

    private func hide() {
        guard let panel else { return }
        services.captureExclusions.remove(panel)
        panel.close()
        self.panel = nil
    }

    // MARK: Place

    /// Puts the bar where the teacher left it, or at the bottom of the main display. If its display is gone, the bar
    /// moves to the main one until the display is back.
    @objc private func place() {
        guard let panel, let main = NSScreen.screens.first else { return }
        let saved = services.settings.controlBarPosition
        let screen = NSScreen.screens.first { $0.displayUUID == saved?.displayUUID } ?? main
        let area = screen.visibleFrame
        let center =
            saved.map { CGPoint(x: area.minX + $0.center.x * area.width, y: area.minY + $0.center.y * area.height) }
            ?? CGPoint(x: area.midX, y: area.minY + 24 + panel.frame.height / 2)
        let size = panel.frame.size
        let frame = CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        panel.setFrame(Self.fit(frame, into: area), display: true)
    }

    private func drag(to origin: CGPoint) {
        guard let panel else { return }
        let pointer = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
        guard let area = (pointer ?? panel.screen ?? NSScreen.screens.first)?.visibleFrame else { return }
        panel.setFrameOrigin(Self.fit(CGRect(origin: origin, size: panel.frame.size), into: area).origin)
    }

    private func savePosition() {
        guard let panel, let screen = panel.screen else { return }
        let area = screen.visibleFrame
        let center = CGPoint(
            x: (panel.frame.midX - area.minX) / area.width,
            y: (panel.frame.midY - area.minY) / area.height
        )
        services.settings.controlBarPosition = WindowPosition(displayUUID: screen.displayUUID, center: center)
    }

    /// The content changed, for example because the whiteboard's buttons appeared. The left edge stays, so that the
    /// button just clicked does not move away from the pointer.
    private func resize(to size: CGSize) {
        guard let panel, size != panel.frame.size, size.width > 0 else { return }
        let frame = CGRect(
            x: panel.frame.minX,
            y: panel.frame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let area = (panel.screen ?? NSScreen.screens.first)?.visibleFrame ?? frame
        panel.setFrame(Self.fit(frame, into: area), display: true)
    }

    // MARK: Self-test

    func selfTest(_ test: SelfTest) async throws {
        guard let panel, let content = panel.contentView, let area = panel.screen?.visibleFrame else {
            test.check("the bar is on screen", false)
            return
        }
        let annotation = services.annotation
        let exclusions = services.captureExclusions
        test.check("the bar is on screen", panel.isVisible && area.contains(panel.frame), "\(panel.frame)")
        test.check("the bar is left out of recordings", exclusions.windowIDs.contains(CGWindowID(panel.windowNumber)))
        await test.snapshot(content, as: "idle")

        let keyboard = KeyboardWatch()
        test.check("a click on Pen starts drawing", await test.click("Pen", in: panel) && annotation.mode == .draw)
        test.check("the bar lies above the overlay", panel.level > .drawingOverlay && panel.isVisible)
        let leavesKeyboard = "the bar leaves the keyboard to the canvas"
        switch keyboard.result(now: NSApp.keyWindow) {
        case .canvasHasIt: test.check(leavesKeyboard, true)
        case .canvasNeverHadIt: test.check(leavesKeyboard, false)
        case .otherAppTookIt: test.skip(leavesKeyboard, "another app took the keyboard from the canvas")
        }
        await test.snapshot(content, as: "drawing")
        test.check("Shapes opens its popup", await test.click("Shapes", in: panel) && panel.childWindows?.count == 1)
        if let popup = panel.childWindows?.first, let popupContent = popup.contentView {
            test.check(
                "popups are left out of recordings",
                exclusions.windowIDs.contains(CGWindowID(popup.windowNumber))
            )
            test.check("popups lie above the bar", popup.level >= panel.level && popup.parent === panel)
            await test.snapshot(popupContent, as: "shapes")
            await test.screenshot(as: "screen-popup", of: panel.screen)
            test.check("a shape is picked", await test.click("Diamond", in: popup) && annotation.tool == .diamond)
        }
        await test.check("the popup closes") { panel.childWindows?.isEmpty ?? true }
        if await test.click("Line width", in: panel), let popup = panel.childWindows?.first?.contentView {
            await test.snapshot(popup, as: "widths")
        }
        _ = await test.click("Line width", in: panel)
        await test.check("a second click closes the popup") { panel.childWindows?.isEmpty ?? true }
        test.check(
            "Color 3 is picked",
            await test.click("Color 3", in: panel)
                && services.settings.colorSelection == .palette(2)
        )

        _ = await test.click("Show whiteboard", in: panel)
        test.check("the whiteboard button works", annotation.whiteboard.isVisible)
        test.check(
            "the bar grows for the page buttons and stays on screen",
            panel.frame.size == content.fittingSize && area.contains(panel.frame),
            "\(panel.frame)"
        )
        if await test.click("Whiteboard options", in: panel), let popup = panel.childWindows?.first?.contentView {
            await test.snapshot(popup, as: "board-options")
            if let window = popup.window, let board = annotation.whiteboard.document {
                let count = board.pages.count
                _ = await test.click("Delete This Page…", in: window)
                test.check("deleting a page asks first", board.pages.count == count)
                let (size, needed) = (window.frame.size, popup.fittingSize)
                test.check(
                    "the popup follows its content",
                    abs(size.width - needed.width) <= 1 && abs(size.height - needed.height) <= 1,
                    "\(size), needs \(needed)"
                )
                await test.snapshot(popup, as: "delete-page")
                _ = await test.click("Delete Page", in: window)
                test.check("then deletes it", board.pages.count == max(count - 1, 1))
            }
        }
        await test.snapshot(content, as: "whiteboard")
        await test.screenshot(as: "screen-whiteboard", of: panel.screen)
        _ = await test.click("Hide whiteboard", in: panel)
        annotation.setMode(.idle)

        // The left end of the bar is free of buttons.
        let grip = CGPoint(x: 10, y: panel.frame.height / 2)
        await test.drag([grip, CGPoint(x: grip.x - 5000, y: grip.y - 5000)], in: panel)
        test.check(
            "the bar cannot be dragged off the screen",
            NSScreen.screens.contains { $0.visibleFrame.contains(panel.frame) },
            "\(panel.frame)"
        )
        let place = panel.frame
        services.settings.showsControlBar = false
        await test.check("the bar can be hidden") { self.panel == nil }
        services.settings.showsControlBar = true
        await test.check("and comes back") { self.panel != nil }
        let distance = hypot((self.panel?.frame.minX ?? 0) - place.minX, (self.panel?.frame.minY ?? 0) - place.minY)
        test.check("in the same place", distance <= 60, "\(distance) pt away")

        test.check(
            "the custom color is picked",
            await test.click("Custom color", in: self.panel ?? panel)
                && services.settings.colorSelection == .custom
        )
        _ = await test.click("Custom color", in: self.panel ?? panel)
        let colors = NSColorPanel.shared
        test.check(
            "a second click opens the color panel above the overlay",
            colors.isVisible && colors.level > .drawingOverlay
                && exclusions.windowIDs.contains(CGWindowID(colors.windowNumber))
        )
        testColorPanel(test, colors)

        await testSettings(test)
        await test.snapshot(SettingsTestPane(content: GeneralSettingsPane(services: services)), as: "settings-general")
        await test.snapshot(SettingsTestPane(content: DrawingSettingsPane(services: services)), as: "settings-drawing")
        await test.snapshot(
            SettingsTestPane(content: ShortcutsSettingsPane(services: services)),
            as: "settings-shortcuts"
        )
    }

    /// The app has one color panel for the custom color and every color well.
    private func testColorPanel(_ test: SelfTest, _ panel: NSColorPanel) {
        let settings = services.settings
        panel.color = .systemGreen
        let custom = settings.customColor
        test.check(
            "the panel picks the custom color",
            custom == NSColor.systemGreen.usingColorSpace(.sRGB).map(SettingsColor.init)
        )

        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let well = NSColorWell(frame: CGRect(x: 0, y: 0, width: 40, height: 20))
        well.color = .systemRed
        window.contentView?.addSubview(well)
        well.activate(true)
        panel.color = .systemBlue
        test.check("a color well takes the panel over", well.color == .systemBlue && settings.customColor == custom)
        test.check("with the settings it expects", panel.isContinuous && panel.hidesOnDeactivate)

        services.annotation.showColorPicker()
        panel.color = .systemOrange
        test.check("the custom color takes it back", well.color == .systemBlue && settings.customColor != custom)
        let last = settings.customColor
        panel.close()
        panel.color = .systemPink
        test.check("a closed panel picks nothing", settings.customColor == last && panel.isContinuous)
        window.close()
    }

    private func testSettings(_ test: SelfTest) async {
        services.settings.showsInDock = true
        await test.check("the Dock icon can be shown") { NSApp.activationPolicy() == .regular }
        services.settings.showsInDock = false
        await test.check("and hidden") { NSApp.activationPolicy() == .accessory }

        let menu = NSApp.mainMenu?.items.first?.submenu
        let quit = menu?.items.first { $0.keyEquivalent == "q" }
        test.check("the app menu quits safely", quit != nil && quit?.action != #selector(NSApplication.terminate))
        guard let menu, let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else {
            test.check("the app menu has settings", false)
            return
        }
        let annotation = services.annotation
        if !annotation.whiteboard.isVisible { annotation.toggleWhiteboard() }
        test.check("a whiteboard covers the screen", annotation.whiteboard.isFullScreen)
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        menu.performActionForItem(at: index)
        func opened() -> NSWindow? {
            NSApp.windows.first {
                !before.contains(ObjectIdentifier($0)) && $0.isVisible && $0.styleMask.contains(.titled)
            }
        }
        await test.check("the settings window opens") { opened() != nil }
        guard let window = opened() else { return }
        test.check("nothing covers it", !annotation.whiteboard.isVisible && annotation.mode != .draw)
        await test.check("it is left out of recordings") {
            services.captureExclusions.windowIDs.contains(CGWindowID(window.windowNumber))
        }
        try? await Task.sleep(for: .milliseconds(500))
        await test.screenshot(as: "screen-settings", of: window.screen)
        LibraryFolderPanel.show(services, on: window) { _ in }
        await test.check("the folder is chosen in a sheet") { window.attachedSheet is NSOpenPanel }
        (window.attachedSheet as? NSOpenPanel)?.cancel(nil)
        await test.check("the sheet closes") { window.attachedSheet == nil }
        window.close()
    }

    /// Moves a frame into an area. If it is too large, its top left corner stays visible.
    static func fit(_ frame: CGRect, into area: CGRect) -> CGRect {
        let x = max(min(frame.minX, area.maxX - frame.width), area.minX)
        let y = min(max(frame.minY, area.minY), area.maxY - frame.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: frame.width, height: frame.height)
    }
}

/// The bar's content. Each feature supplies its own section.
struct ControlBarView: View {
    let services: AppServices
    var onDrag: (CGPoint) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onResize: (CGSize) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "line.3.horizontal")
                .rotationEffect(.degrees(90))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 18, height: 28)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            section(RecordingControls(services: services))
            AnnotationControls(services: services)
            ControlBarDivider()
            section(CameraControls(services: services))
            ControlBarButton("Hide control bar", systemImage: "xmark", hint: "show it again from the menu bar") {
                services.settings.showsControlBar = false
            }
        }
        .padding(6)
        .fixedSize()
        .background(DragArea(onDrag: onDrag, onEnd: onDragEnd))
        .background(PanelBackground(cornerRadius: 14))
        .onGeometryChange(for: CGSize.self, of: \.size, action: onResize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chalkcast Controls")
    }

    /// A feature's controls and a divider, or nothing at all for a feature without controls.
    private func section(_ content: some View) -> some View {
        Group(subviews: content) { controls in
            if !controls.isEmpty {
                HStack(spacing: 2) { controls }
                ControlBarDivider()
            }
        }
    }
}

/// Moves the bar when it is dragged between its buttons.
private struct DragArea: NSViewRepresentable {
    let onDrag: (CGPoint) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    final class DragView: NSView {
        var onDrag: (CGPoint) -> Void = { _ in }
        var onEnd: () -> Void = {}
        /// Where the pointer holds the window.
        private var grip: CGPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { grip = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let grip, let window else { return }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            onDrag(CGPoint(x: pointer.x - grip.x, y: pointer.y - grip.y))
        }

        override func mouseUp(with event: NSEvent) {
            if grip != nil { onEnd() }
            grip = nil
        }
    }
}

/// A settings pane as the settings window shows it.
private struct SettingsTestPane<Content: View>: View {
    let content: Content

    var body: some View { SettingsView.pane(content).frame(width: 560) }
}
