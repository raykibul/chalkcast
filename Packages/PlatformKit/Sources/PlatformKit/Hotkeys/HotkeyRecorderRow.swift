import KeyboardShortcuts
import SwiftUI

/// One settings row: the action's title and a field that records a new shortcut.
///
/// Use it inside a `Form`: `ForEach(HotkeyAction.allCases) { HotkeyRecorderRow($0, manager: hotkeys) }`.
public struct HotkeyRecorderRow: View {
    private let action: HotkeyAction
    private let manager: HotkeyManager

    public init(_ action: HotkeyAction, manager: HotkeyManager) {
        self.action = action
        self.manager = manager
    }

    public var body: some View {
        LabeledContent {
            KeyboardShortcuts.Recorder(for: action.name) { _ in manager.reload() }
        } label: {
            Text(action.title)
            if let other = manager.conflict(for: action) {
                Text("Also used by “\(other.title)”").foregroundStyle(.red)
            }
        }
    }
}
