import KeyboardShortcuts

/// Storage and system registration of shortcuts. A protocol because the real one registers system-wide
/// hotkeys and always writes to `UserDefaults.standard`, neither of which a test may do.
@MainActor
protocol HotkeyBackend {
    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut?
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction)
    /// Replaces any earlier handler.
    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void)
    /// Makes sure the shortcuts of these actions are registered with the system. Safe to repeat.
    func activate(_ actions: [HotkeyAction])
}

struct SystemHotkeyBackend: HotkeyBackend {
    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? {
        KeyboardShortcuts.getShortcut(for: action.name)
    }

    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction) {
        KeyboardShortcuts.setShortcut(shortcut, for: action.name)
    }

    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void) {
        KeyboardShortcuts.removeHandler(for: action.name)
        // Carbon delivers hotkey events on the main run loop.
        KeyboardShortcuts.onKeyDown(for: action.name) { MainActor.assumeIsolated { handler() } }
    }

    func activate(_ actions: [HotkeyAction]) {
        KeyboardShortcuts.enable(actions.map(\.name))
    }
}

extension HotkeyAction {
    /// Creating a name stores its default shortcut in `UserDefaults.standard` if nothing is stored yet.
    var name: KeyboardShortcuts.Name { .init(rawValue, default: defaultShortcut) }
}
