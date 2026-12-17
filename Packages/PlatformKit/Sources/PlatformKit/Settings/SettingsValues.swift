import CoreGraphics
import Foundation

/// A color as stored in settings: sRGB components from 0 to 1.
public struct SettingsColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    var isValid: Bool { [red, green, blue, alpha].allSatisfy { (0...1).contains($0) } }
}

/// Which color is in use: a palette slot (0 to 5, keys 1–6) or the custom color.
public enum ColorSelection: Codable, Hashable, Sendable {
    case palette(Int)
    case custom
}

/// Countdown before recording starts, in seconds.
public enum CountdownLength: Int, CaseIterable, Sendable {
    case off = 0
    case three = 3
    case five = 5
}

/// What happens to the background in the camera bubble. Maps to CameraKit's `BackgroundEffect`, together with
/// `SettingsStore.blurStrength` and `SettingsStore.backgroundReplacement`.
public enum BackgroundMode: String, CaseIterable, Sendable {
    case none
    case blur
    case remove
    case replace
}

/// The background used by `BackgroundMode.replace`.
public enum BackgroundChoice: Codable, Hashable, Sendable {
    case color(SettingsColor)
    /// A picture chosen by the user. The file may have been moved or deleted since.
    case image(URL)
    /// One of CameraKit's built-in pictures, by its identifier.
    case builtIn(String)
}

/// How the teacher left the camera bubble on one display.
public struct BubblePlacement: Codable, Hashable, Sendable {
    /// `CGDisplayCreateUUIDFromDisplayID` as a string; display ids change between restarts. Nil = main display.
    public var displayUUID: String?
    /// The bubble's center as a fraction of the display's visible frame, so that it survives a change of
    /// resolution: 0 to 1, or -1 to 2 for one that is partly off the screen. The unit and axis direction are AppKit's:
    /// (0, 0) is the bottom left.
    public var center: CGPoint
    /// Raw value of CameraKit's `BubbleCorner` if the bubble sits in one. Goes before `center`.
    public var corner: String?
    /// As `SettingsStore.bubbleSize`.
    public var size: String
    /// As `SettingsStore.bubbleCustomHeight`.
    public var customHeight: Double?

    public init(
        displayUUID: String? = nil,
        center: CGPoint,
        corner: String? = nil,
        size: String,
        customHeight: Double? = nil
    ) {
        self.displayUUID = displayUUID
        self.center = center
        self.corner = corner
        self.size = size
        self.customHeight = customHeight
    }
}

/// What the teacher chose to record, so that the next recording starts with one shortcut.
public enum SavedTarget: Codable, Hashable, Sendable {
    /// See `BubblePosition.displayUUID`. The display may be disconnected.
    case display(uuid: String?)
    /// A single window. Which one is not saved: window numbers mean nothing after a restart, and titles are private.
    case window
    /// `SettingsStore.lastRegion`.
    case region
    /// The camera picture alone, full frame.
    case camera
}

/// The region recorded last, offered again next time.
public struct SavedRegion: Codable, Hashable, Sendable {
    /// See `BubblePlacement.displayUUID`.
    public var displayUUID: String?
    /// In whatever display coordinates the caller uses for `CaptureTarget.region`. May no longer fit the display.
    public var rect: CGRect

    public init(displayUUID: String? = nil, rect: CGRect) {
        self.displayUUID = displayUUID
        self.rect = rect
    }
}

/// Where the teacher left a floating window.
public struct WindowPosition: Codable, Hashable, Sendable {
    /// `CGDisplayCreateUUIDFromDisplayID` as a string.
    public var displayUUID: String
    /// The window's center as a fraction (0 to 1) of the display's visible frame. (0, 0) is the bottom left.
    public var center: CGPoint

    public init(displayUUID: String, center: CGPoint) {
        self.displayUUID = displayUUID
        self.center = center
    }
}
