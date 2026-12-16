import CoreGraphics

/// An sRGB color with straight (not premultiplied) alpha.
public struct InkColor: Codable, Hashable, Sendable {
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

    /// `0xRRGGBB`.
    public init(hex: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    public func multiplyingAlpha(by factor: Double) -> InkColor {
        var copy = self
        copy.alpha *= factor
        return copy
    }

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    public static let red = InkColor(hex: 0xE53935)
    public static let blue = InkColor(hex: 0x1E88E5)
    public static let green = InkColor(hex: 0x43A047)
    public static let yellow = InkColor(hex: 0xFDD835)
    public static let black = InkColor(hex: 0x111111)
    public static let white = InkColor(hex: 0xFFFFFF)

    /// Slots 1 to 6, selected with the number keys in draw mode.
    public static let defaultPalette: [InkColor] = [.red, .blue, .green, .yellow, .black, .white]
}
