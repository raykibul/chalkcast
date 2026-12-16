import AppKit
import Observation

/// Chalkcast's own windows that viewers should see (spec 3.2): drawing overlay, whiteboard, camera bubble and click
/// rings. Everything else the app shows, down to menus and tooltips, stays out of recordings without being listed.
@MainActor
@Observable
final class RecordedWindows {
    /// Window numbers as ScreenCaptureKit knows them. Changes while recording, so observe it.
    private(set) var windowIDs: Set<CGWindowID> = []

    /// Puts `window` in recordings until it closes; hiding it with `orderOut` keeps it listed. Call this as soon as the
    /// window exists, because a running recording takes a few frames to include it.
    func add(_ window: NSWindow) {
        guard window.windowNumber > 0 else {
            assertionFailure("Window has no number yet, create it with defer: false")
            return
        }
        let id = CGWindowID(window.windowNumber)
        guard !windowIDs.contains(id) else { return }
        windowIDs.insert(id)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        if window.windowNumber > 0 { windowIDs.remove(CGWindowID(window.windowNumber)) }
    }
}
