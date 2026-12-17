import CoreGraphics

/// What happens to everything behind the presenter.
public enum BackgroundEffect: Sendable, Equatable {
    /// The camera picture as it is.
    case none
    /// Blurs the room. `strength` runs from 0 (untouched) to 1 (very strong) and is clamped.
    case blur(strength: Double)
    /// Makes the room transparent, so only the person is drawn.
    case remove
    /// Puts something else behind the person.
    case replace(BackgroundReplacement)

    var needsMask: Bool {
        switch self {
        case .none: false
        case .blur(let strength): strength > 0
        case .remove, .replace: true
        }
    }
}

/// A border around the person, drawn when the background is removed.
public struct PersonOutline: Sendable, Equatable {
    public enum Style: String, CaseIterable, Sendable {
        /// An even line, like the white border of a sticker.
        case line
        /// Light that fades outward.
        case glow
    }

    public var style: Style
    /// sRGB, 0 to 1.
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(style: Style, red: Double, green: Double, blue: Double) {
        self.style = style
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// What `BackgroundEffect.replace` shows behind the person.
public enum BackgroundReplacement: Sendable, Equatable {
    /// An opaque color; components are sRGB, 0 to 1.
    case color(red: Double, green: Double, blue: Double)
    /// A picture, scaled to fill the frame and cropped evenly. Never mirrored, so writing in it stays readable.
    case image(BackgroundImage)
    /// One of the backgrounds that come with the app.
    case builtIn(BuiltInBackground)
}

/// A picture to use as a background. Compares by identity of the underlying `CGImage`, so keep one value around
/// instead of decoding the file again for every change.
public struct BackgroundImage: Sendable, Equatable {
    public let cgImage: CGImage

    public init(_ cgImage: CGImage) { self.cgImage = cgImage }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.cgImage === rhs.cgImage }
}
