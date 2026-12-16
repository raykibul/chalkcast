import AnnotationKit

/// How highlighter strokes blend.
///
/// A real highlighter multiplies: paper takes the ink's color and black text stays black. Over figures and boards in
/// our own canvas that is done exactly. Over other apps it cannot be: the window server composites our window with
/// `ours + (1 - alpha) * theirs`, with one alpha for all three channels, so we never get to multiply their pixels.
///
/// The best that formula can do: with a multiply factor `m` per channel (white where there is no ink), we emit
/// `alpha = 1 - min(m)` and the premultiplied color `m - min(m)`. Over white that gives exactly `m`, the same as a true
/// multiply, and over black it leaves the smallest possible haze, clearly less than plain transparency for any
/// color that is not fully saturated. Dark text under the highlighter therefore stays as dark as it can.
///
/// Multiplying makes ink invisible on dark boards, and white ink invisible everywhere. Both use plain transparency.
struct HighlighterInk {
    /// Factor for what is already on our canvas.
    let multiplier: (red: Double, green: Double, blue: Double)
    /// Color for the part of a pixel that our canvas does not cover, premultiplied.
    let overlay: (red: Double, green: Double, blue: Double, alpha: Double)

    /// Nil when the ink should be blended normally.
    init?(color: InkColor, onDarkBoard: Bool) {
        let isAlmostWhite = min(color.red, color.green, color.blue) > 0.85
        guard !onDarkBoard, !isAlmostWhite else { return nil }
        func factor(_ channel: Double) -> Double { 1 - color.alpha * (1 - channel) }
        multiplier = (factor(color.red), factor(color.green), factor(color.blue))
        let lowest = min(multiplier.red, multiplier.green, multiplier.blue)
        overlay = (multiplier.red - lowest, multiplier.green - lowest, multiplier.blue - lowest, 1 - lowest)
    }
}
