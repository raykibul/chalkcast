import AnnotationKit
import AppKit
import PlatformKit

/// Keeps the settings and every `ToolController` in step, in both directions: a key pressed on one display changes the
/// tool everywhere, and so does the control bar or the settings window.
@MainActor
final class ToolSync {
    /// What both sides have in common.
    private struct Choice: Equatable {
        var tool: Tool
        var color: InkColor
        var width: WidthPreset
    }

    private let settings: SettingsStore
    private var controllers: [(controller: ToolController, shown: Choice)] = []

    init(settings: SettingsStore) { self.settings = settings }

    func start() { observeChanges(of: self) { $0.sync() } }

    func add(_ controller: ToolController) {
        apply(choice, to: controller)
        controllers.append((controller, choice))
        sync()
    }

    /// Runs by itself after every change. Call it to have an effect at once.
    func sync() {
        for (controller, shown) in controllers {
            let current = Choice(tool: controller.tool, color: controller.color, width: controller.width)
            // Only what was changed on the canvas, since the settings may have changed elsewhere meanwhile.
            if current.tool != shown.tool { settings.currentTool = current.tool.rawValue }
            if current.color != shown.color { select(current.color) }
            if current.width != shown.width { settings.widthIndex = index(of: current.width) }
        }
        let choice = choice
        for index in controllers.indices {
            apply(choice, to: controllers[index].controller)
            controllers[index].shown = choice
        }
    }

    private var choice: Choice {
        Choice(
            tool: settings.value(\.currentTool, default: .pen),
            color: InkColor(settings.currentColor),
            width: WidthPreset.allCases[settings.widthIndex]
        )
    }

    private func apply(_ choice: Choice, to controller: ToolController) {
        // Assigning an equal value would still count as a change.
        func set<Value: Equatable>(_ property: ReferenceWritableKeyPath<ToolController, Value>, _ value: Value) {
            if controller[keyPath: property] != value { controller[keyPath: property] = value }
        }
        set(\.palette, settings.palette.map(InkColor.init))
        set(\.presetWidths, Dictionary(uniqueKeysWithValues: zip(WidthPreset.allCases, settings.widthPresets)))
        set(\.laserLifetime, settings.laserDuration)
        set(\.fadePenLifetime, settings.fadePenDuration)
        set(\.tool, choice.tool)
        if controller.color != choice.color { controller.setColor(choice.color) }
        if controller.width != choice.width { controller.setWidth(choice.width) }
    }

    private func select(_ color: InkColor) {
        if let slot = settings.palette.firstIndex(where: { InkColor($0) == color }) {
            settings.colorSelection = .palette(slot)
        } else {
            settings.customColor = SettingsColor(color)
            settings.colorSelection = .custom
        }
    }

    private func index(of width: WidthPreset) -> Int { WidthPreset.allCases.firstIndex(of: width) ?? 1 }
}

extension InkColor {
    init(_ color: SettingsColor) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}

extension SettingsColor {
    init(_ color: InkColor) {
        self.init(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}

extension SettingsColor {
    /// Expects an sRGB color. Wide-gamut colors lie outside 0...1 and are cut off.
    init(_ color: NSColor) {
        func part(_ value: CGFloat) -> Double { min(max(value, 0), 1) }
        self.init(red: part(color.redComponent), green: part(color.greenComponent), blue: part(color.blueComponent))
    }
}

extension BoardBackground {
    @MainActor
    init(_ settings: SettingsStore) {
        self.init(
            board: settings.value(\.whiteboardColor, default: .white),
            pattern: settings.value(\.whiteboardPattern, default: .plain)
        )
    }
}
