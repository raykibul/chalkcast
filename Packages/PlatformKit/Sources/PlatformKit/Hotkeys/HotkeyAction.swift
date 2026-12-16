import KeyboardShortcuts

/// The global shortcuts of spec section 8. Draw-mode keys (P, H, 1–6, Esc...) are handled by the overlay, not here.
public enum HotkeyAction: String, CaseIterable, Sendable, Identifiable {
    case toggleDraw
    case toggleRecording
    case togglePause
    case toggleCamera
    case toggleWhiteboard
    case clearDrawings

    public var id: Self { self }

    /// Label for the settings window.
    public var title: String {
        switch self {
        case .toggleDraw: "Toggle draw / pointer mode"
        case .toggleRecording: "Start / stop recording"
        case .togglePause: "Pause / resume recording"
        case .toggleCamera: "Show / hide camera bubble"
        case .toggleWhiteboard: "Show / hide whiteboard"
        case .clearDrawings: "Clear drawings"
        }
    }

    var defaultShortcut: KeyboardShortcuts.Shortcut {
        let key: KeyboardShortcuts.Key =
            switch self {
            case .toggleDraw: .d
            case .toggleRecording: .r
            case .togglePause: .p
            case .toggleCamera: .c
            case .toggleWhiteboard: .w
            case .clearDrawings: .k
            }
        return .init(key, modifiers: [.option, .command])
    }
}
