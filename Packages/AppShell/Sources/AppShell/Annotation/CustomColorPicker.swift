import AppKit
import PlatformKit

/// Shows the system's color panel for the custom color, above the overlay and outside recordings. The whole app has only
/// one such panel, so it is given back when it closes or a color well, such as those in Settings, takes it over.
@MainActor
final class CustomColorPicker: NSObject {
    /// Whose colors the panel picks, if not those of a color well.
    private static weak var owner: CustomColorPicker?

    private let exclusions: CaptureExclusions
    private var onPick: (SettingsColor) -> Void = { _ in }

    init(exclusions: CaptureExclusions) { self.exclusions = exclusions }

    func show(_ color: SettingsColor, onPick: @escaping (SettingsColor) -> Void) {
        self.onPick = onPick
        // They would take the colors picked here for theirs.
        for well in Self.activeWells { well.deactivate() }
        Self.owner?.giveBack()
        Self.owner = self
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
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(giveBack),
            name: NSWindow.willCloseNotification,
            object: panel
        )
    }

    /// Does nothing if the panel is closed or picks colors for something else.
    func close() {
        guard Self.owner === self else { return }
        giveBack()
        NSColorPanel.shared.orderOut(nil)
    }

    /// Leaves the panel as AppKit set it up.
    @objc private func giveBack() {
        guard Self.owner === self else { return }
        Self.owner = nil
        let panel = NSColorPanel.shared
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: panel)
        panel.setTarget(nil)
        panel.setAction(nil)
        panel.level = .floating
        panel.hidesOnDeactivate = true
        panel.isContinuous = true
        exclusions.remove(panel)
    }

    private static var activeWells: [NSColorWell] {
        func wells(in view: NSView) -> [NSColorWell] {
            [view as? NSColorWell].compactMap(\.self) + view.subviews.flatMap(wells)
        }
        return NSApp.windows.compactMap(\.contentView).flatMap(wells).filter(\.isActive)
    }

    @objc private func colorChanged(_ panel: NSColorPanel) {
        guard Self.activeWells.isEmpty else { return giveBack() }
        if let color = panel.color.usingColorSpace(.sRGB) { onPick(SettingsColor(color)) }
    }
}
