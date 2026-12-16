import AnnotationKit
import PlatformKit
import SwiftUI

extension Tool {
    var title: String {
        switch self {
        case .pen: "Pen"
        case .highlighter: "Highlighter"
        case .fadePen: "Fade pen"
        case .line: "Line"
        case .arrow: "Arrow"
        case .rect: "Rectangle"
        case .ellipse: "Ellipse"
        case .diamond: "Diamond"
        case .text: "Text"
        case .laser: "Laser pointer"
        case .eraser: "Eraser"
        case .select: "Select and move"
        }
    }

    var systemImage: String {
        switch self {
        case .pen: "pencil"
        case .highlighter: "highlighter"
        case .fadePen: "scribble.variable"
        case .line: "line.diagonal"
        case .arrow: "line.diagonal.arrow"
        case .rect: "rectangle"
        case .ellipse: "circle"
        case .diamond: "diamond"
        case .text: "textformat"
        case .laser: "laser.burst"
        case .eraser: "eraser"
        case .select: "lasso"
        }
    }

    /// For the tooltip: the key in draw mode, or what the tool does if it has none (spec section 8).
    var hint: String {
        switch self {
        case .pen: "P"
        case .highlighter: "H"
        case .fadePen: "strokes disappear by themselves"
        case .line, .arrow, .rect, .ellipse, .diamond: "S"
        case .text: "T"
        case .laser: "L"
        case .eraser: "E"
        case .select: "drag to move or resize drawings"
        }
    }
}

extension WidthPreset {
    var title: String {
        switch self {
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        case .extraThick: "Extra thick"
        }
    }
}

extension BoardBackground.Board {
    var title: String {
        switch self {
        case .white: "White"
        case .black: "Black"
        case .green: "Green"
        }
    }
}

extension BoardBackground.Pattern {
    var title: String {
        switch self {
        case .plain: "Plain"
        case .grid: "Grid"
        case .lines: "Lines"
        case .dots: "Dots"
        }
    }
}

/// Choices that the settings window and the control bar both offer.
@MainActor
struct BoardSettings {
    let settings: SettingsStore

    var board: Binding<BoardBackground.Board> {
        Binding {
            settings.value(\.whiteboardColor, default: .white)
        } set: {
            settings.whiteboardColor = $0.rawValue
        }
    }

    var pattern: Binding<BoardBackground.Pattern> {
        Binding {
            settings.value(\.whiteboardPattern, default: .plain)
        } set: {
            settings.whiteboardPattern = $0.rawValue
        }
    }
}
