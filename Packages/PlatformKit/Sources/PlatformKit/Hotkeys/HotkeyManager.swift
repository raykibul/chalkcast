import KeyboardShortcuts
import Observation
import SwiftUI

/// Global shortcuts (spec section 8). Needs no Accessibility permission.
///
/// Create one for the whole app. A shortcut is taken from other apps only once its action has a handler.
@MainActor
@Observable
public final class HotkeyManager {
    private var shortcuts: [HotkeyAction: KeyboardShortcuts.Shortcut] = [:]
    @ObservationIgnored private var handlers: [HotkeyAction: @MainActor () -> Void] = [:]
    @ObservationIgnored private let backend: any HotkeyBackend
    private var systemShortcuts: Set<KeyboardShortcuts.Shortcut> = []
    @ObservationIgnored private let readSystemShortcuts: @MainActor () -> Set<KeyboardShortcuts.Shortcut>

    public convenience init() {
        self.init(backend: SystemHotkeyBackend())
    }

    /// Keeps shortcuts in memory and registers nothing with the system, for tests and sandboxed runs. Use
    /// `trigger(_:)` in place of key presses.
    public static func inMemory() -> HotkeyManager { HotkeyManager(backend: InMemoryHotkeyBackend()) }

    /// Like `inMemory()`, on a Mac where macOS uses the default shortcuts of these actions itself.
    public static func inMemory(clashingWith actions: [HotkeyAction]) -> HotkeyManager {
        let shortcuts = Set(actions.map(\.defaultShortcut))
        return HotkeyManager(backend: InMemoryHotkeyBackend()) { shortcuts }
    }

    init(
        backend: any HotkeyBackend,
        systemShortcuts: @escaping @MainActor () -> Set<KeyboardShortcuts.Shortcut> = SystemShortcuts.enabled
    ) {
        self.backend = backend
        readSystemShortcuts = systemShortcuts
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

    /// The current shortcut for a menu item.
    public func keyboardShortcut(for action: HotkeyAction) -> KeyboardShortcut? {
        guard let shortcut = shortcuts[action], let key = shortcut.nsMenuItemKeyEquivalent?.first else { return nil }
        var modifiers: EventModifiers = []
        if shortcut.modifiers.contains(.command) { modifiers.insert(.command) }
        if shortcut.modifiers.contains(.option) { modifiers.insert(.option) }
        if shortcut.modifiers.contains(.control) { modifiers.insert(.control) }
        if shortcut.modifiers.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: modifiers, localization: .custom)
    }

    /// Whether macOS itself uses the action's shortcut, as it does ⌥⌘D for hiding the Dock. Then a key press may never
    /// arrive here, or do both. The user can turn the shortcut off in System Settings.
    public func isUsedBySystem(_ action: HotkeyAction) -> Bool {
        shortcuts[action].map(systemShortcuts.contains) ?? false
    }

    /// For an action whose shortcut macOS uses itself: the same one with Control added, as text such as "⌃⌥⌘D". Nil if
    /// there is no clash, or that one is taken, too.
    public func alternativeDescription(for action: HotkeyAction) -> String? {
        alternative(for: action).map { "\($0)" }
    }

    /// Switches to the shortcut that `alternativeDescription(for:)` describes.
    public func useAlternative(for action: HotkeyAction) {
        guard let shortcut = alternative(for: action) else { return }
        backend.setShortcut(shortcut, for: action)
        reload()
    }

    private func alternative(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? {
        guard isUsedBySystem(action), let shortcut = shortcuts[action], let key = shortcut.key else { return nil }
        let other = KeyboardShortcuts.Shortcut(key, modifiers: shortcut.modifiers.union(.control))
        guard other != shortcut, !systemShortcuts.contains(other), !shortcuts.values.contains(other) else { return nil }
        return other
    }

    /// Reads the system's shortcuts again. Call it when showing the shortcut settings.
    public func refreshSystemShortcuts() {
        let current = readSystemShortcuts()
        if current != systemShortcuts { systemShortcuts = current }
    }

    /// False for `inMemory()`, since the recorder field always writes to the real settings.
    var canRecordShortcuts: Bool { backend.storesShortcuts }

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
        refreshSystemShortcuts()
    }
}
