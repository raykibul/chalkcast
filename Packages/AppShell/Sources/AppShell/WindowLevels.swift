import AppKit

/// Order of Chalkcast's floating windows, lowest first. All lie above full-screen apps (spec 5.5).
extension NSWindow.Level {
    static let drawingOverlay = NSWindow.Level.screenSaver
    static let whiteboard = above(.drawingOverlay)
    static let cameraBubble = above(.whiteboard)
    static let controlBar = above(.cameraBubble)
    /// Popups of the control bar, the color picker, and the countdown.
    static let controlBarPopup = above(.controlBar)

    private static func above(_ level: NSWindow.Level) -> NSWindow.Level { .init(rawValue: level.rawValue + 1) }
}
