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
            if manager.canRecordShortcuts {
                KeyboardShortcuts.Recorder(for: action.name) { _ in manager.reload() }
            } else {
                Text(manager.shortcutDescription(for: action) ?? "None").foregroundStyle(.secondary)
            }
        } label: {
            Text(action.title)
            if let other = manager.conflict(for: action) {
                Text("Also used by “\(other.title)”").foregroundStyle(.red)
            }
            if manager.isUsedBySystem(action) {
                Text("macOS also uses this shortcut, so it may not work").foregroundStyle(.orange)
                if let alternative = manager.alternativeDescription(for: action) {
                    Button("Use \(alternative) Instead") { manager.useAlternative(for: action) }
                        .controlSize(.small)
                }
            }
        }
    }
}
