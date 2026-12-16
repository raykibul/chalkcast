import KeyboardShortcuts
import Observation

/// Global shortcuts (spec section 8). Needs no Accessibility permission.
///
/// Create one for the whole app. A shortcut is taken from other apps only once its action has a handler.
@MainActor
@Observable
public final class HotkeyManager {
    private var shortcuts: [HotkeyAction: KeyboardShortcuts.Shortcut] = [:]
    @ObservationIgnored private var handlers: [HotkeyAction: @MainActor () -> Void] = [:]
    @ObservationIgnored private let backend: any HotkeyBackend

    public convenience init() {
        self.init(backend: SystemHotkeyBackend())
    }

    /// Keeps shortcuts in memory and registers nothing with the system, for tests and sandboxed runs. Use
    /// `trigger(_:)` in place of key presses.
    public static func inMemory() -> HotkeyManager { HotkeyManager(backend: InMemoryHotkeyBackend()) }

    init(backend: any HotkeyBackend) {
        self.backend = backend
        reload()
    }

    /// Runs `handler` on every press of the action's shortcut, replacing an earlier handler.
    public func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void) {
        backend.setHandler(for: action, handler)
        handlers[action] = handler
        reload()
    }

    /// Runs the action's handler as if its shortcut had been pressed.
    public func trigger(_ action: HotkeyAction) { handlers[action]?() }

    /// The current shortcut as text such as "⌥⌘D", for menus and tooltips; nil if the user removed it.
    public func shortcutDescription(for action: HotkeyAction) -> String? {
        shortcuts[action].map { "\($0)" }
    }

    /// Another action using the same shortcut, if any. One key press would trigger both.
    public func conflict(for action: HotkeyAction) -> HotkeyAction? {
        guard let shortcut = shortcuts[action] else { return nil }
        return HotkeyAction.allCases.first { $0 != action && shortcuts[$0] == shortcut }
    }

    /// Puts every shortcut back to the spec's default.
    public func resetToDefaults() {
        for action in HotkeyAction.allCases { backend.setShortcut(action.defaultShortcut, for: action) }
        reload()
    }

    /// Call after anything changed a stored shortcut.
    func reload() {
        // The package unregisters a key combination as soon as one action stops using it, even if another
        // action still does. It also registers every shortcut it stores, even without a handler.
        backend.activateOnly(Set(handlers.keys))
        var current: [HotkeyAction: KeyboardShortcuts.Shortcut] = [:]
        for action in HotkeyAction.allCases { current[action] = backend.shortcut(for: action) }
        if current != shortcuts { shortcuts = current }
    }
}
