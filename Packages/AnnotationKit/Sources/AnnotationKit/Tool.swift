import CoreGraphics
import Foundation

public enum Tool: String, CaseIterable, Codable, Sendable {
    case pen, highlighter, fadePen, line, arrow, rect, ellipse, diamond, text, laser, eraser, select

    public static let shapes: [Tool] = [.line, .arrow, .rect, .ellipse, .diamond]

    public var isShape: Bool { Self.shapes.contains(self) }

    /// The kind of figure the tool draws; nil for the eraser and the select tool.
    var figureKind: Figure.Kind? {
        switch self {
        case .pen, .fadePen: .stroke
        case .highlighter: .highlighter
        case .line: .line
        case .arrow: .arrow
        case .rect: .rect
        case .ellipse: .ellipse
        case .diamond: .diamond
        case .text: .text
        case .laser: .laser
        case .eraser, .select: nil
        }
    }
}

public enum WidthPreset: String, CaseIterable, Codable, Sendable {
    case thin, medium, thick, extraThick

    /// Line width in points for a kind of figure. A highlighter covers a line of text, so it is much wider.
    public func width(for kind: Figure.Kind) -> Double {
        let base: Double =
            switch self {
            case .thin: 2
            case .medium: 4
            case .thick: 8
            case .extraThick: 14
            }
        return kind == .highlighter ? 4 + base * 4 : base
    }

    var wider: WidthPreset { stepped(by: 1) }
    var thinner: WidthPreset { stepped(by: -1) }

    private func stepped(by offset: Int) -> WidthPreset {
        let all = Self.allCases
        let index = (all.firstIndex(of: self) ?? 0) + offset
        return all[min(max(index, 0), all.count - 1)]
    }
}

/// The modifier keys that tools react to.
public struct InputModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let shift = InputModifiers(rawValue: 1)
    public static let command = InputModifiers(rawValue: 2)
    public static let option = InputModifiers(rawValue: 4)
    public static let control = InputModifiers(rawValue: 8)
}

/// One pointer event, free of AppKit types.
public struct PointerInput: Sendable {
    public var location: CGPoint
    /// 0...1; 1 for mouse and trackpad.
    public var pressure: Float
    /// On the clock of `NSEvent.timestamp`, which is also that of `CACurrentMediaTime()`.
    public var timestamp: TimeInterval
    public var modifiers: InputModifiers
    public var clickCount: Int

    public init(
        location: CGPoint,
        pressure: Float = 1,
        timestamp: TimeInterval,
        modifiers: InputModifiers = [],
        clickCount: Int = 1
    ) {
        self.location = location
        self.pressure = pressure
        self.timestamp = timestamp
        self.modifiers = modifiers
        self.clickCount = clickCount
    }
}

/// What a key press means in draw mode (spec section 8).
public enum DrawModeAction: Equatable, Sendable {
    case selectTool(Tool)
    /// S: the last used shape, or the next one if a shape is already active.
    case cycleShapes
    /// Index into the palette, starting at 0.
    case selectColor(Int)
    case widerStroke, thinnerStroke
    case undo, redo
    case deleteSelection
    case nextPage, previousPage
    case exit

    public enum Key: Equatable, Sendable {
        case character(Character)
        case escape, delete, leftArrow, rightArrow
    }

    public init?(key: Key, modifiers: InputModifiers = []) {
        if case .character(let character) = key, character.lowercased() == "z", modifiers.contains(.command) {
            switch modifiers {
            case .command: self = .undo
            case [.command, .shift]: self = .redo
            default: return nil
            }
            return
        }
        // Other shortcuts with ⌘, ⌥ or ⌃ belong to the app or the system.
        guard modifiers.isSubset(of: .shift) else { return nil }
        switch key {
        case .escape: self = .exit
        case .delete: self = .deleteSelection
        case .leftArrow: self = .previousPage
        case .rightArrow: self = .nextPage
        case .character(let character):
            switch character.lowercased() {
            case "p": self = .selectTool(.pen)
            case "h": self = .selectTool(.highlighter)
            case "s": self = .cycleShapes
            case "t": self = .selectTool(.text)
            case "l": self = .selectTool(.laser)
            case "e": self = .selectTool(.eraser)
            case "[": self = .thinnerStroke
            case "]": self = .widerStroke
            case "1", "2", "3", "4", "5", "6":
                self = .selectColor((character.wholeNumberValue ?? 1) - 1)
            default: return nil
            }
        }
    }
}
