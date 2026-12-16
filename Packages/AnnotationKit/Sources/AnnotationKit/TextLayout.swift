import CoreGraphics
import CoreText
import Foundation

/// Lays out a text figure. Lines break only where the user pressed Return.
public struct TextLayout {
    public let size: CGSize
    public let font: CTFont
    /// Distance between baselines. Editors must use the same fixed line height to match the rendered text.
    public let lineHeight: CGFloat
    private let descent: CGFloat
    private let lines: [String]

    public init(_ text: String, fontSize: Double) {
        font = Self.font(size: fontSize)
        descent = CTFontGetDescent(font)
        lineHeight = (CTFontGetAscent(font) + descent + CTFontGetLeading(font)).rounded(.up)
        lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var width: CGFloat = 0
        for line in lines {
            width = max(width, CTLineGetTypographicBounds(Self.line(line, font: font, color: nil), nil, nil, nil))
        }
        size = CGSize(width: width.rounded(.up), height: lineHeight * CGFloat(lines.count))
    }

    /// The font of all text figures: the bold system font, which stays readable over busy screens.
    public static func font(size: Double) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    }

    /// Draws into a context whose y axis points down.
    public func draw(in context: CGContext, at origin: CGPoint, color: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (index, text) in lines.enumerated() {
            let baseline = origin.y + lineHeight * CGFloat(index + 1) - descent
            context.textPosition = CGPoint(x: origin.x, y: baseline)
            CTLineDraw(Self.line(text, font: font, color: color), context)
        }
    }

    private static func line(_ text: String, font: CTFont, color: CGColor?) -> CTLine {
        var attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font as Any]
        if let color { attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = color }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
