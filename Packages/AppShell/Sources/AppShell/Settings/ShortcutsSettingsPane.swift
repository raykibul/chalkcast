import AppKit
import PlatformKit
import SwiftUI

struct ShortcutsSettingsPane: View {
    let services: AppServices

    private static let drawingKeys = [
        ("Pen, highlighter, text", "P, H, T"),
        ("Shapes (press again for the next one)", "S"),
        ("Laser pointer, eraser", "L, E"),
        ("Colors", "1 – 6"),
        ("Thinner, thicker line", "[  ]"),
        ("Undo, redo", "⌘Z, ⇧⌘Z"),
        ("Previous, next whiteboard page", "←  →"),
    ]

    /// Two ways to stop, which differ in what happens to the drawings.
    private var stoppingKeys: [(String, String)] {
        let toggle = services.hotkeys.shortcutDescription(for: .toggleDraw)
        return [
            ("Stop and keep drawings", [toggle, "⌘Q"].compactMap(\.self).joined(separator: ", ")),
            ("Stop and hide drawings", "Esc"),
        ]
    }

    var body: some View {
        let hotkeys = services.hotkeys
        Form {
            Section {
                ForEach(HotkeyAction.allCases) { HotkeyRecorderRow($0, manager: hotkeys) }
            } header: {
                Text("In Every App")
            } footer: {
                HStack {
                    Button("Restore Defaults") { hotkeys.resetToDefaults() }
                    if HotkeyAction.allCases.contains(where: hotkeys.isUsedBySystem) {
                        Button("Open Keyboard Settings…", action: openKeyboardSettings)
                            .help("Turn off the macOS shortcut under Keyboard Shortcuts, or choose another one here")
                    }
                }
            }
            Section("While Drawing") {
                ForEach(Self.drawingKeys + stoppingKeys, id: \.0) { action, key in LabeledContent(action, value: key) }
            }
        }
        .onAppear { hotkeys.refreshSystemShortcuts() }
        // The user may come back from System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hotkeys.refreshSystemShortcuts()
        }
    }

    private func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
