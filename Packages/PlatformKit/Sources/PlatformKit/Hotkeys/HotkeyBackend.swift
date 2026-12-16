import KeyboardShortcuts

/// Storage and system registration of shortcuts. A protocol because the real one registers system-wide
/// hotkeys and always writes to `UserDefaults.standard`, neither of which a test may do.
@MainActor
protocol HotkeyBackend {
    /// Whether shortcuts are kept in `UserDefaults.standard`.
    var storesShortcuts: Bool { get }
    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut?
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction)
    /// Replaces any earlier handler.
    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void)
    /// Registers the shortcuts of exactly these actions with the system and releases all others. Safe to repeat.
    func activateOnly(_ actions: Set<HotkeyAction>)
}

struct SystemHotkeyBackend: HotkeyBackend {
    let storesShortcuts = true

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

    func activateOnly(_ actions: Set<HotkeyAction>) {
        // Release first: an unused action may share its shortcut with a used one.
        KeyboardShortcuts.disable(HotkeyAction.allCases.filter { !actions.contains($0) }.map(\.name))
        KeyboardShortcuts.enable(actions.map(\.name))
    }
}

/// Touches neither the system nor `UserDefaults`.
final class InMemoryHotkeyBackend: HotkeyBackend {
    let storesShortcuts = false
    private var stored = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0, $0.defaultShortcut) })

    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? { stored[action] }
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction) { stored[action] = shortcut }
    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void) {}
    func activateOnly(_ actions: Set<HotkeyAction>) {}
}

extension HotkeyAction {
    /// Creating a name stores its default shortcut in `UserDefaults.standard` if nothing is stored yet.
    var name: KeyboardShortcuts.Name { .init(rawValue, default: defaultShortcut) }
}
