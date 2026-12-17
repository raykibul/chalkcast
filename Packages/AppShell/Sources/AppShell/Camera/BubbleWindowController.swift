import AppKit
import CameraKit
import PlatformKit

/// A connected display and the name under which the bubble's place on it is remembered.
struct BubbleDisplay: Equatable {
    var uuid: String
    var screen: BubbleScreen

    /// All displays, the one with the menu bar first.
    @MainActor static func connected() -> [BubbleDisplay] {
        NSScreen.screens.map { screen in
            BubbleDisplay(
                uuid: screen.displayUUID,
                screen: .init(
                    frame: screen.frame,
                    visibleFrame: screen.visibleFrame,
                    reservedBottom: ControlBarController.reservedHeight
                )
            )
        }
    }
}

/// The bubble's window: where it is, how large, and what the mouse does to it (spec 7.3).
///
/// Part of the recording.
@MainActor
final class BubbleWindowController {
    private struct SizeChoice: Equatable {
        var size: String
        var customHeight: Double?
    }

    private enum Interaction {
        case move(start: CGRect, from: CGPoint)
        case resize(start: CGRect, from: CGPoint, edges: BubbleEdges, screen: BubbleScreen)
    }

    let panel: NSPanel
    let picture: CameraBubbleView
    private(set) var isShown = false
    /// Where the bubble is, or where it is gliding to.
    private var frame = CGRect(x: 0, y: 0, width: 220, height: 220)

    private let settings: SettingsStore
    private let connectedDisplays: @MainActor () -> [BubbleDisplay]
    /// While recording, the recorded area. The bubble treats it as the only display, so it can't leave the video.
    private var stage: BubbleDisplay?
    /// Where the bubble was left in a recorded area. Kept apart, so that it goes back to its old place afterwards.
    private var stagePlacements: [BubblePlacement]?
    private let orderFront: @MainActor (NSWindow) -> Void
    private let content: BubbleContentView
    private var interaction: Interaction?
    private var cursorIsChanged = false
    private lazy var pointer = PointerWatcher { [weak self] in self?.pointerMoved(to: $0) }
    private let notifications: NotificationCenter
    private var screenObserver: (any NSObjectProtocol)?
    /// What the current frame was made from, to tell the teacher's changes of the settings from our own.
    private var applied: SizeChoice
    private var geometry: BubbleGeometry

    init(
        settings: SettingsStore,
        recordedWindows: RecordedWindows,
        displays: @escaping @MainActor () -> [BubbleDisplay],
        orderFront: @escaping @MainActor (NSWindow) -> Void,
        notifications: NotificationCenter = .default
    ) {
        self.settings = settings
        self.notifications = notifications
        connectedDisplays = displays
        self.orderFront = orderFront
        applied = SizeChoice(size: settings.bubbleSize, customHeight: settings.bubbleCustomHeight)
        geometry = BubbleGeometry(
            shape: settings.value(\.bubbleShape, default: .circle),
            mayLeaveScreen: settings.backgroundMode == .remove
        )

        panel = BubblePanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "Camera Bubble"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.level = .cameraBubble
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        recordedWindows.add(panel)
        picture = CameraBubbleView(frame: frame)
        picture.shape = geometry.shape
        content = BubbleContentView(picture: picture)
        panel.contentView = content
        content.controller = self

        observeChanges(of: self) { $0.settingsChanged() }
        screenObserver = notifications.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.displaysChanged() }
        }
    }

    isolated deinit {
        pointer.stop()
        if let screenObserver { notifications.removeObserver(screenObserver) }
        panel.close()
    }

    // MARK: Showing

    func show(_ pipeline: CameraPipeline) {
        guard !isShown else { return }
        settingsChanged()
        isShown = true
        place()
        picture.connect(to: pipeline)
        let fades = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = fades ? 0 : 1
        orderFront(panel)
        if fades {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
        }
        pointer.start()
    }

    /// Takes the bubble off the screen. The caller stops the camera.
    func hide() {
        guard isShown else { return }
        isShown = false
        interaction = nil
        pointer.stop()
        restoreCursor()
        content.showsOutline = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
        picture.disconnect()
        picture.clear()
    }

    // MARK: Place and size

    private func displays() -> [BubbleDisplay] { stage.map { [$0] } ?? connectedDisplays() }

    /// Latest first.
    private var placements: [BubblePlacement] {
        get { stagePlacements ?? settings.bubblePlacements }
        set { if stagePlacements == nil { settings.bubblePlacements = newValue } else { stagePlacements = newValue } }
    }

    /// Moves the bubble into the recorded area and keeps it there; nil lets it go back to where it was. Call it again
    /// when the area moves. Returns false, and leaves the bubble alone, if the area is too small for it.
    @discardableResult
    func stay(in area: RecordedArea?) -> Bool {
        settingsChanged()
        guard let area, geometry.fits(in: area.visibleFrame) else {
            leaveStage()
            return area == nil
        }
        // The control bar is not over a window or region, or at least need not be.
        let reserved = area.isWholeDisplay ? ControlBarController.reservedHeight : 0
        let next = BubbleDisplay(
            uuid: area.displayUUID,
            screen: .init(frame: area.frame, visibleFrame: area.visibleFrame, reservedBottom: reserved)
        )
        guard next != stage else { return true }
        let connected = connectedDisplays()
        let isAtHome = area.isWholeDisplay && preferredDisplay(in: connected)?.uuid == area.displayUUID
        if stage?.uuid != next.uuid || stagePlacements == nil, !isAtHome {
            var placement =
                placements.first
                ?? BubblePlacement(center: .zero, corner: BubbleCorner.bottomRight.rawValue, size: settings.bubbleSize)
            placement.displayUUID = next.uuid
            // A place far outside another area could leave nothing of the teacher in the video.
            placement.center.x = min(max(placement.center.x, 0), 1)
            placement.center.y = min(max(placement.center.y, 0), 1)
            stagePlacements = [placement]
        }
        stage = next
        // A drag ends inside the new area by itself.
        if isShown, interaction == nil { place() }
        return true
    }

    private func leaveStage() {
        guard stage != nil else { return }
        stage = nil
        if stagePlacements != nil {
            stagePlacements = nil
            keepSizeOfPlacement(SizeChoice(size: settings.bubbleSize, customHeight: settings.bubbleCustomHeight))
        }
        if isShown, interaction == nil { place() }
    }

    /// Gives the remembered place a size chosen meanwhile. Otherwise the bubble would come back in its old one.
    private func keepSizeOfPlacement(_ choice: SizeChoice) {
        guard let display = preferredDisplay(in: displays()),
            let index = placements.firstIndex(where: { $0.displayUUID == display.uuid })
        else { return }
        placements[index].size = choice.size
        placements[index].customHeight = choice.customHeight
    }

    /// Where the bubble is, or would appear.
    var currentDisplay: BubbleDisplay? {
        let displays = displays()
        if isShown, let screen = geometry.screen(for: frame, in: displays.map(\.screen)) {
            return displays.first { $0.screen == screen }
        }
        return preferredDisplay(in: displays)
    }

    /// The display used last, or the one with the menu bar while that is not connected.
    private func preferredDisplay(in displays: [BubbleDisplay]) -> BubbleDisplay? {
        let last = placements.first
        return displays.first { $0.uuid == last?.displayUUID } ?? displays.first
    }

    /// Puts the bubble where it was left on its display.
    private func place() {
        guard let display = preferredDisplay(in: displays()) else { return }
        let saved = placements.first { $0.displayUUID == display.uuid }
        if let saved { setSize(SizeChoice(size: saved.size, customHeight: saved.customHeight)) }
        let size = size(on: display.screen)
        let corner = saved.map { $0.corner.flatMap(BubbleCorner.init) } ?? .bottomRight
        let frame: CGRect
        if let corner {
            frame = geometry.frame(size: size, in: corner, of: display.screen)
        } else {
            let area = display.screen.visibleFrame
            let center = saved?.center ?? .zero
            frame = CGRect(
                x: area.minX + center.x * area.width - size.width / 2,
                y: area.minY + center.y * area.height - size.height / 2,
                width: size.width,
                height: size.height
            )
        }
        setFrame(geometry.clamped(frame, to: display.screen))
    }

    private func setFrame(_ frame: CGRect, isAnimated: Bool = false) {
        self.frame = frame
        // Through the animator even without an animation: that ends one that is still running, which would otherwise
        // put the old size back.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = isAnimated ? 0.18 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
        if !isAnimated { panel.setFrame(frame, display: true) }
    }

    private func size(on screen: BubbleScreen) -> CGSize {
        if let height = applied.customHeight { return geometry.size(height: height, on: screen) }
        return geometry.size(for: BubbleSize(rawValue: applied.size) ?? .medium, on: screen)
    }

    private func setSize(_ choice: SizeChoice) {
        applied = choice
        settings.bubbleSize = choice.size
        settings.bubbleCustomHeight = choice.customHeight
    }

    /// Remembers the frame for its display, which becomes the one to appear on next time.
    private func remember(_ frame: CGRect) {
        let displays = displays()
        guard let screen = geometry.screen(for: frame, in: displays.map(\.screen)),
            let display = displays.first(where: { $0.screen == screen })
        else { return }
        let area = screen.visibleFrame
        let placement = BubblePlacement(
            displayUUID: display.uuid,
            center: CGPoint(x: (frame.midX - area.minX) / area.width, y: (frame.midY - area.minY) / area.height),
            corner: geometry.corner(of: frame, on: screen)?.rawValue,
            size: applied.size,
            customHeight: applied.customHeight
        )
        placements = [placement] + placements.filter { $0.displayUUID != display.uuid }
    }

    /// Runs one turn after a change. Whatever goes back to the remembered size calls it first, since that would undo a
    /// change which has not been seen yet.
    private func settingsChanged() {
        let shape = settings.value(\.bubbleShape, default: BubbleShape.circle)
        let choice = SizeChoice(size: settings.bubbleSize, customHeight: settings.bubbleCustomHeight)
        let mayLeaveScreen = settings.backgroundMode == .remove
        let freedomChanged = mayLeaveScreen != geometry.mayLeaveScreen
        guard shape != geometry.shape || choice != applied || freedomChanged else { return }
        let sizeChanged = choice != applied
        let onlyFreedomChanged = !sizeChanged && shape == geometry.shape
        applied = choice
        geometry.mayLeaveScreen = mayLeaveScreen
        geometry.shape = shape
        picture.shape = shape
        content.shape = shape
        guard isShown else {
            if sizeChanged { keepSizeOfPlacement(choice) }
            return
        }
        guard let screen = currentDisplay?.screen else { return }
        interaction = nil
        // Back inside the screen when there is a background again. The place outside is kept for the next time.
        if onlyFreedomChanged { return place() }
        setFrame(geometry.resized(frame, to: size(on: screen), on: screen))
        if sizeChanged { remember(frame) }
    }

    /// Also called when only the Dock or the menu bar changed.
    private func displaysChanged() {
        guard isShown else { return }
        settingsChanged()
        interaction = nil
        place()
    }

    func move(to corner: BubbleCorner) {
        guard isShown, let screen = currentDisplay?.screen else { return }
        settle(at: geometry.frame(size: frame.size, in: corner, of: screen))
    }

    /// Moves the bubble to its final place and remembers it.
    private func settle(at frame: CGRect) {
        remember(frame)
        setFrame(frame, isAnimated: panel.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // MARK: Mouse, in screen coordinates

    func pointerDown(at point: CGPoint) {
        guard isShown, isPicture(at: point) else { return }
        // Picks it up where it is, even on its way to a corner.
        setFrame(panel.frame)
        let edges = geometry.edges(at: point, in: frame)
        if !edges.isEmpty, let screen = currentDisplay?.screen {
            interaction = .resize(start: frame, from: point, edges: edges, screen: screen)
        } else {
            interaction = .move(start: frame, from: point)
            NSCursor.closedHand.set()
            cursorIsChanged = true
        }
    }

    func pointerDragged(to point: CGPoint) {
        switch interaction {
        case .move(let start, let from):
            frame = start.offsetBy(dx: point.x - from.x, dy: point.y - from.y)
            panel.setFrameOrigin(frame.origin)
        case .resize(let start, let from, let edges, let screen):
            let translation = CGSize(width: point.x - from.x, height: point.y - from.y)
            frame = geometry.resized(start, dragging: edges, by: translation, on: screen)
            panel.setFrame(frame, display: true)
        case nil: break
        }
    }

    func pointerUp(at point: CGPoint) {
        pointerDragged(to: point)
        switch interaction {
        case .move(let start, _) where frame != start:
            settle(at: geometry.dropped(frame, on: displays().map(\.screen)))
        case .resize(let start, _, _, _) where frame != start:
            setSize(SizeChoice(size: applied.size, customHeight: frame.height))
            remember(frame)
        default: break
        }
        interaction = nil
        pointerMoved(to: point, isPressed: false)
    }

    /// The whole window would catch clicks, also where nothing is drawn, so it only listens while the pointer is over
    /// the picture. During a drag nothing changes; one that began elsewhere, such as a pen stroke, has nothing to do with
    /// the bubble.
    func pointerMoved(to point: CGPoint, isPressed: Bool = NSEvent.pressedMouseButtons != 0) {
        guard isShown, interaction == nil else { return }
        guard !isPressed else {
            content.showsOutline = false
            return
        }
        let isOver = isPicture(at: point)
        if panel.ignoresMouseEvents == isOver { panel.ignoresMouseEvents = !isOver }
        let edges = isOver ? geometry.edges(at: point, in: panel.frame) : []
        content.showsOutline = !edges.isEmpty
        if let position = edges.resizePosition {
            NSCursor.frameResize(position: position, directions: .all).set()
            cursorIsChanged = true
        } else {
            restoreCursor()
        }
    }

    var showsOutline: Bool { content.showsOutline }

    /// Off while a self-test pretends that the pointer is somewhere.
    var followsPointer = true {
        didSet { if followsPointer, isShown { pointer.start() } else { pointer.stop() } }
    }

    private func restoreCursor() {
        guard cursorIsChanged else { return }
        cursorIsChanged = false
        NSCursor.arrow.set()
    }

    private func isPicture(at point: CGPoint) -> Bool {
        picture.isVisible(at: CGPoint(x: point.x - panel.frame.minX, y: point.y - panel.frame.minY))
    }
}

extension BubbleEdges {
    fileprivate var resizePosition: NSCursor.FrameResizePosition? {
        switch self {
        case [.left, .top]: .topLeft
        case [.right, .top]: .topRight
        case [.left, .bottom]: .bottomLeft
        case [.right, .bottom]: .bottomRight
        case .left: .left
        case .right: .right
        case .top: .top
        case .bottom: .bottom
        default: nil
        }
    }
}

/// Never takes the keyboard away from the app the teacher is showing.
private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// The default would keep a bubble that is being dragged off the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// The camera picture, an outline that shows where the bubble can be resized, and the mouse.
private final class BubbleContentView: NSView {
    weak var controller: BubbleWindowController?
    private let picture: CameraBubbleView
    private let outline = CAShapeLayer()
    private let outlineView = NSView()

    var shape: BubbleShape { didSet { needsLayout = true } }
    var showsOutline = false {
        didSet { if showsOutline != oldValue { outlineView.isHidden = !showsOutline } }
    }

    init(picture: CameraBubbleView) {
        self.picture = picture
        shape = picture.shape
        super.init(frame: picture.frame)
        wantsLayer = true
        picture.autoresizingMask = [.width, .height]
        addSubview(picture)
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 3
        outline.shadowOpacity = 0.5
        outline.shadowRadius = 1.5
        outline.shadowOffset = .zero
        outlineView.frame = bounds
        outlineView.autoresizingMask = [.width, .height]
        outlineView.wantsLayer = true
        outlineView.layer?.addSublayer(outline)
        outlineView.isHidden = true
        addSubview(outlineView)

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Camera bubble")
        setAccessibilityHelp("Drag to move it, or drag its edge to change its size.")
        setAccessibilityCustomActions(
            BubbleCorner.allCases.map { corner in
                NSAccessibilityCustomAction(name: "Move to \(corner.title)") { [weak self] in
                    self?.controller?.move(to: corner)
                    return true
                }
            }
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let line = bounds.insetBy(dx: 2, dy: 2)
        let radius = shape == .circle ? line.height / 2 : line.height * 0.12
        outline.frame = bounds
        outline.path = CGPath(roundedRect: line, cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self
            )
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? { self }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // The window moves during a drag, so positions inside it would jump; the screen does not move.
    override func mouseDown(with event: NSEvent) { controller?.pointerDown(at: NSEvent.mouseLocation) }
    override func mouseDragged(with event: NSEvent) { controller?.pointerDragged(to: NSEvent.mouseLocation) }
    override func mouseUp(with event: NSEvent) { controller?.pointerUp(at: NSEvent.mouseLocation) }
    override func mouseMoved(with event: NSEvent) { controller?.pointerMoved(to: NSEvent.mouseLocation) }
    override func mouseExited(with event: NSEvent) { controller?.pointerMoved(to: NSEvent.mouseLocation) }
}

/// Reports the pointer's position wherever it is. Watching the mouse, unlike the keyboard, needs no permission.
@MainActor
private final class PointerWatcher {
    private let handler: @MainActor (CGPoint) -> Void
    private var monitors: [Any] = []
    private var timer: Timer?

    init(_ handler: @escaping @MainActor (CGPoint) -> Void) { self.handler = handler }

    func start() {
        guard monitors.isEmpty else { return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .scrollWheel]
        // Monitors and timer all call on the main thread.
        let report: @Sendable () -> Void = { [weak self] in MainActor.assumeIsolated { self?.report() } }
        if let other = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { _ in report() }) {
            monitors.append(other)
        }
        let own = NSEvent.addLocalMonitorForEvents(matching: events) { event in
            report()
            return event
        }
        if let own { monitors.append(own) }
        // Windows of this app only tell about moves if they ask for them, so look now and then as well.
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in report() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        self.report()
    }

    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        timer?.invalidate()
        timer = nil
    }

    private func report() { handler(NSEvent.mouseLocation) }
}
