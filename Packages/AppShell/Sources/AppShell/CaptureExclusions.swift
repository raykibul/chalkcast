import AppKit
import Observation

/// Chalkcast's own windows that must not appear in a recording: control bar, countdown, settings, library and so on.
/// The drawing overlay and the camera bubble are never registered, because viewers should see them (spec 3.2).
@MainActor
@Observable
final class CaptureExclusions {
    /// Window numbers as ScreenCaptureKit knows them. Changes while recording, so observe it.
    private(set) var windowIDs: Set<CGWindowID> = []

    @ObservationIgnored private var windows: [ObjectIdentifier: (window: NSWindow, id: CGWindowID)] = [:]

    /// Call after the window was first put on screen; before that it has no window number.
    func add(_ window: NSWindow) {
        guard window.windowNumber > 0 else {
            assertionFailure("Window has no number yet")
            return
        }
        windows[ObjectIdentifier(window)] = (window, CGWindowID(window.windowNumber))
        windowIDs = Set(windows.values.map(\.id))
    }

    /// Call when the window closes for good.
    func remove(_ window: NSWindow) {
        windows[ObjectIdentifier(window)] = nil
        windowIDs = Set(windows.values.map(\.id))
    }
}
