import AppKit
import PlatformKit

/// Shows the system's color panel for the custom color, above the overlay and outside recordings.
@MainActor
final class CustomColorPicker: NSObject {
    private let exclusions: CaptureExclusions
    private var onPick: (SettingsColor) -> Void = { _ in }

    init(exclusions: CaptureExclusions) { self.exclusions = exclusions }

    func show(_ color: SettingsColor, onPick: @escaping (SettingsColor) -> Void) {
        self.onPick = onPick
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        // Only when the mouse is released, so that recoloring a selection is one undo step.
        panel.isContinuous = false
        panel.setTarget(nil)
        panel.color = NSColor(cgColor: color.cgColor) ?? .systemPurple
        panel.setTarget(self)
        panel.setAction(#selector(colorChanged))
        panel.level = .controlBarPopup
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
        exclusions.add(panel)
    }

    /// Other color wells, such as those in Settings, share the panel.
    func close() {
        guard NSColorPanel.sharedColorPanelExists else { return }
        let panel = NSColorPanel.shared
        panel.setTarget(nil)
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isContinuous = true
        exclusions.remove(panel)
        panel.orderOut(nil)
    }

    @objc private func colorChanged(_ panel: NSColorPanel) {
        if let color = panel.color.usingColorSpace(.sRGB) { onPick(SettingsColor(color)) }
    }
}
