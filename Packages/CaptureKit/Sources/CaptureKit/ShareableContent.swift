@preconcurrency import ScreenCaptureKit

public struct ShareableDisplay: Sendable, Identifiable, Equatable {
    public var id: CGDirectDisplayID
    /// In points, in the global space with the origin at the top left of the main display.
    public var frame: CGRect
}

public struct ShareableWindow: Sendable, Identifiable, Equatable {
    public var id: CGWindowID
    public var title: String
    public var applicationName: String
    public var bundleIdentifier: String
    /// In points, in the global space with the origin at the top left of the main display.
    public var frame: CGRect
}

/// What can be recorded right now.
public enum ShareableContent {
    /// Throws `RecordingError.screenRecordingNotPermitted` instead of asking for permission.
    public static func displays() async throws -> [ShareableDisplay] {
        try await content().displays.map { ShareableDisplay(id: $0.displayID, frame: $0.frame) }
    }

    /// Ordinary titled windows of other apps that are on screen, front to back.
    public static func windows() async throws -> [ShareableWindow] {
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        return try await content().windows.compactMap { window in
            guard let app = window.owningApplication, app.processID != ownProcess, window.windowLayer == 0,
                let title = window.title, !title.isEmpty, window.frame.width >= 50, window.frame.height >= 50
            else { return nil }
            return ShareableWindow(
                id: window.windowID,
                title: title,
                applicationName: app.applicationName,
                bundleIdentifier: app.bundleIdentifier,
                frame: window.frame
            )
        }
    }

    private static func content() async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw RecordingError.screenRecordingNotPermitted }
        return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    }
}
