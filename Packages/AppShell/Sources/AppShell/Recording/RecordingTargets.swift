import AppKit
import CaptureKit
import Observation
import PlatformKit

struct RecordableDisplay: Identifiable, Equatable, Sendable {
    var id: CGDirectDisplayID
    /// Stays the same between restarts, unlike `id`.
    var uuid: String
    var name: String
    /// In AppKit coordinates.
    var frame: CGRect
    /// The frame without menu bar and Dock.
    var visibleFrame: CGRect

    @MainActor static func connected() -> [RecordableDisplay] {
        NSScreen.screens.compactMap { screen in
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let id = screen.deviceDescription[key] as? CGDirectDisplayID else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return RecordableDisplay(
                id: id,
                uuid: uuid.flatMap { CFUUIDCreateString(nil, $0) as String? } ?? "display \(id)",
                name: screen.localizedName,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame
            )
        }
    }

    /// Converts a region of this display (points, origin at the top left) to AppKit coordinates.
    func appKitRect(of region: CGRect) -> CGRect {
        CGRect(
            x: frame.minX + region.minX,
            y: frame.maxY - region.maxY,
            width: region.width,
            height: region.height
        )
    }
}

struct RecordableWindow: Identifiable, Equatable, Sendable {
    var id: CGWindowID
    var title: String
    var applicationName: String
    var bundleIdentifier: String
    /// In points, with the origin at the top left of the main display.
    var frame: CGRect
}

extension RecordableWindow {
    init(_ window: ShareableWindow) {
        self.init(
            id: window.id,
            title: window.title,
            applicationName: window.applicationName,
            bundleIdentifier: window.bundleIdentifier,
            frame: window.frame
        )
    }
}

/// Lists windows and makes preview pictures.
@MainActor
protocol TargetCatalog {
    func windows() async throws -> [RecordableWindow]
    /// With only these windows of Chalkcast. Nil when there is no picture, for example without permission.
    func thumbnail(of target: CaptureTarget, showing windowIDs: [CGWindowID]) async -> CGImage?
}

struct ScreenTargetCatalog: TargetCatalog {
    private nonisolated static let thumbnailSize: CGFloat = 480

    func windows() async throws -> [RecordableWindow] {
        try await ShareableContent.windows().map(RecordableWindow.init)
    }

    func thumbnail(of target: CaptureTarget, showing windowIDs: [CGWindowID]) async -> CGImage? {
        guard let image = try? await Screenshotter.capture(target, visibleWindowIDs: windowIDs) else { return nil }
        return await Self.scaledDown(image)
    }

    /// Full-size pictures of every window would take hundreds of megabytes.
    private nonisolated static func scaledDown(_ image: CGImage) async -> CGImage? {
        let scale = min(1, thumbnailSize / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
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
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// Made-up windows and pictures for the sandbox.
struct SampleTargetCatalog: TargetCatalog {
    var sampleWindows = [
        RecordableWindow(
            id: 900_001,
            title: "Photosynthesis",
            applicationName: "Keynote",
            bundleIdentifier: "com.apple.iWork.Keynote",
            frame: CGRect(x: 80, y: 80, width: 960, height: 600)
        ),
        RecordableWindow(
            id: 900_002,
            title: "Week 3 – Fractions",
            applicationName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            frame: CGRect(x: 200, y: 120, width: 900, height: 700)
        ),
        RecordableWindow(
            id: 900_003,
            title: "Reading list",
            applicationName: "Notes",
            bundleIdentifier: "com.apple.Notes",
            frame: CGRect(x: 300, y: 160, width: 500, height: 640)
        ),
    ]

    func windows() async throws -> [RecordableWindow] { sampleWindows }

    func thumbnail(of target: CaptureTarget, showing windowIDs: [CGWindowID]) async -> CGImage? {
        switch target {
        case .window(let id):
            let size = sampleWindows.first { $0.id == id }?.frame.size ?? CGSize(width: 480, height: 300)
            return SamplePicture.make(width: 480, height: Int(480 * size.height / size.width), seed: Int(id % 7))
        case .display, .region, .camera:
            return SamplePicture.make(width: 480, height: 300, seed: 0)
        }
    }
}

/// A drawn stand-in for a picture of the screen.
enum SamplePicture {
    static func make(width: Int, height: Int, seed: Int) -> CGImage? {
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
        let size = CGSize(width: width, height: height)
        let hue = CGFloat(seed) / 7
        let top = NSColor(hue: hue, saturation: 0.35, brightness: 0.95, alpha: 1).cgColor
        let bottom = NSColor(hue: hue + 0.1, saturation: 0.55, brightness: 0.7, alpha: 1).cgColor
        if let gradient = CGGradient(colorsSpace: nil, colors: [bottom, top] as CFArray, locations: nil) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
        context.setFillColor(CGColor(gray: 1, alpha: 0.75))
        for (row, share) in [0.55, 0.8, 0.7, 0.4].enumerated() {
            let line = CGRect(
                x: size.width * 0.1,
                y: size.height * (0.75 - 0.15 * CGFloat(row)),
                width: size.width * 0.8 * share,
                height: size.height * 0.06
            )
            context.fill(line)
        }
        return context.makeImage()
    }
}

/// What a recording will show, and where that is on the screen.
struct ResolvedTarget: Equatable {
    var capture: CaptureTarget
    var name: String
    /// In AppKit coordinates, for placing the countdown.
    var area: CGRect
    var display: RecordableDisplay
}

/// Remembers what to record and finds it again before every recording.
@MainActor
@Observable
final class RecordingTargets {
    enum Resolution: Equatable {
        case ready(ResolvedTarget)
        /// The teacher has to choose. Recording something else instead could show what nobody should see.
        case needsChoice(reason: String?)
    }

    private(set) var displays: [RecordableDisplay]
    /// The chosen window, while Chalkcast runs.
    private(set) var window: RecordableWindow?
    let catalog: any TargetCatalog
    /// Windows of Chalkcast, which are never offered, for the self-test to record.
    @ObservationIgnored var ownWindows: [RecordableWindow] = []

    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let connectedDisplays: @MainActor () -> [RecordableDisplay]

    init(
        settings: SettingsStore,
        catalog: any TargetCatalog,
        displays: @escaping @MainActor () -> [RecordableDisplay] = RecordableDisplay.connected
    ) {
        self.settings = settings
        self.catalog = catalog
        connectedDisplays = displays
        self.displays = displays()
    }

    func refreshDisplays() {
        let current = connectedDisplays()
        if current != displays { displays = current }
    }

    // MARK: Choosing

    var choice: SavedTarget? { settings.recordingTarget }

    func choose(_ display: RecordableDisplay) { settings.recordingTarget = .display(uuid: display.uuid) }

    func choose(_ window: RecordableWindow) {
        self.window = window
        settings.recordingTarget = .window
    }

    func chooseCamera() { settings.recordingTarget = .camera }

    func choose(_ region: SavedRegion) {
        settings.lastRegion = region
        settings.recordingTarget = .region
    }

    // MARK: Describing

    /// Short name of the choice for buttons and menus.
    var summary: String {
        switch choice {
        case .display(let uuid): displays.first { $0.uuid == uuid }?.name ?? "Disconnected Display"
        case .window: window.map(\.applicationName) ?? "Choose a Window"
        case .region: "Area of the Screen"
        case .camera: "Camera Only"
        case nil: displays.count == 1 ? displays[0].name : "Choose What to Record"
        }
    }

    var symbol: String {
        switch choice {
        case .window: "macwindow"
        case .region: "rectangle.dashed"
        case .camera: "person.crop.rectangle"
        case .display, nil: "display"
        }
    }

    // MARK: Finding

    /// Finds the chosen display, window or region as it is now.
    func resolve() async throws -> Resolution {
        refreshDisplays()
        switch choice {
        case nil:
            // With several displays, guessing might record the wrong one.
            guard displays.count == 1 else { return .needsChoice(reason: nil) }
            return .ready(target(for: displays[0]))
        case .display(let uuid):
            guard let display = displays.first(where: { $0.uuid == uuid }) else {
                return .needsChoice(reason: "The display you recorded last is not connected.")
            }
            return .ready(target(for: display))
        case .window:
            guard let window else { return .needsChoice(reason: "Choose the window to record.") }
            let windows = try await catalog.windows() + ownWindows
            guard let current = windows.first(where: { $0.id == window.id }) else {
                return .needsChoice(reason: "The window you chose is closed, minimized or on another desktop.")
            }
            self.window = current
            return target(for: current).map { .ready($0) } ?? .needsChoice(reason: nil)
        case .region:
            guard let region = settings.lastRegion else {
                return .needsChoice(reason: "Choose the area to record.")
            }
            guard let target = target(for: region) else {
                return .needsChoice(reason: "The area you recorded last is no longer available.")
            }
            return .ready(target)
        case .camera:
            guard let main = displays.first else { return .needsChoice(reason: nil) }
            // Nowhere on the screen; the countdown and notices appear on the main display.
            return .ready(ResolvedTarget(capture: .camera, name: "Camera", area: main.frame, display: main))
        }
    }

    private func target(for display: RecordableDisplay) -> ResolvedTarget {
        ResolvedTarget(capture: .display(display.id), name: display.name, area: display.frame, display: display)
    }

    /// `window.frame` is where the window is now.
    func target(for window: RecordableWindow) -> ResolvedTarget? {
        // ScreenCaptureKit counts from the top left of the main display, which AppKit lists first.
        guard let main = displays.first else { return nil }
        let frame = CGRect(
            x: window.frame.minX,
            y: main.frame.maxY - window.frame.maxY,
            width: window.frame.width,
            height: window.frame.height
        )
        func overlap(_ display: RecordableDisplay) -> CGFloat {
            let shared = display.frame.intersection(frame)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let display = displays.max { overlap($0) < overlap($1) } ?? main
        return ResolvedTarget(
            capture: .window(window.id),
            name: window.applicationName,
            area: overlap(display) > 0 ? frame : display.frame,
            display: display
        )
    }

    /// A display or an area that is being recorded, where it is now. Nil while its display is not connected.
    func current(_ target: ResolvedTarget) -> ResolvedTarget? {
        guard let display = displays.first(where: { $0.uuid == target.display.uuid }) else { return nil }
        var area = display.frame
        if case .region(_, let rect) = target.capture {
            // With a smaller resolution, a part of it may be gone.
            area = display.appKitRect(of: rect).intersection(display.frame)
            guard !area.isEmpty else { return nil }
        }
        return ResolvedTarget(capture: target.capture, name: target.name, area: area, display: display)
    }

    private func target(for region: SavedRegion) -> ResolvedTarget? {
        guard let display = displays.first(where: { $0.uuid == region.displayUUID }) else { return nil }
        // The display may have a smaller resolution now.
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        guard region.rect.width >= RegionSelection.minimumSide, region.rect.height >= RegionSelection.minimumSide,
            bounds.contains(region.rect)
        else { return nil }
        return ResolvedTarget(
            capture: .region(display.id, region.rect),
            name: "Area of \(display.name)",
            area: display.appKitRect(of: region.rect),
            display: display
        )
    }
}
