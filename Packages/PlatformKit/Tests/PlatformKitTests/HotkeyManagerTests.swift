import KeyboardShortcuts
import Testing

@testable import PlatformKit

/// Behaves like the package, including that changing one action's shortcut unregisters the old combination
/// for every action.
@MainActor
private final class FakeHotkeyBackend: HotkeyBackend {
    var stored = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0, $0.defaultShortcut) })
    var handlers: [HotkeyAction: @MainActor () -> Void] = [:]
    var registered: Set<KeyboardShortcuts.Shortcut> = []

    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? { stored[action] }
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction) {
        if let old = stored[action] { registered.remove(old) }
        stored[action] = shortcut
        if let shortcut { registered.insert(shortcut) }
    }
    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void) {
        handlers[action] = handler
    }
    func activate(_ actions: [HotkeyAction]) { registered.formUnion(actions.compactMap { stored[$0] }) }

    func press(_ shortcut: KeyboardShortcuts.Shortcut) {
        guard registered.contains(shortcut) else { return }
        for (action, handler) in handlers where stored[action] == shortcut { handler() }
    }
}

@MainActor
struct HotkeyManagerTests {
    private let backend = FakeHotkeyBackend()

    @Test func defaultsMatchTheSpec() {
        let expected: [HotkeyAction: KeyboardShortcuts.Key] = [
            .toggleDraw: .d, .toggleRecording: .r, .togglePause: .p, .toggleCamera: .c, .toggleWhiteboard: .w,
            .clearDrawings: .k,
        ]
        for action in HotkeyAction.allCases {
            #expect(action.defaultShortcut.key == expected[action])
            #expect(action.defaultShortcut.modifiers == [.option, .command])
        }
    }

    @Test func pressRunsOnlyTheLatestHandlerOfThatAction() {
        let manager = HotkeyManager(backend: backend)
        var calls: [String] = []
        manager.setHandler(for: .toggleDraw) { calls.append("old") }
        manager.setHandler(for: .toggleDraw) { calls.append("draw") }
        manager.setHandler(for: .togglePause) { calls.append("pause") }
        backend.press(HotkeyAction.toggleDraw.defaultShortcut)
        #expect(calls == ["draw"])
    }

    @Test func resolvingAConflictKeepsTheOtherActionWorking() {
        let manager = HotkeyManager(backend: backend)
        var pauses = 0
        manager.setHandler(for: .toggleDraw) {}
        manager.setHandler(for: .togglePause) { pauses += 1 }
        let shared = HotkeyAction.togglePause.defaultShortcut

        backend.setShortcut(shared, for: .toggleDraw)
        manager.reload()
        #expect(manager.conflict(for: .toggleDraw) == .togglePause)
        #expect(manager.conflict(for: .togglePause) == .toggleDraw)

        backend.setShortcut(HotkeyAction.toggleDraw.defaultShortcut, for: .toggleDraw)
        manager.reload()
        #expect(manager.conflict(for: .togglePause) == nil)
        backend.press(shared)
        #expect(pauses == 1)
    }

    @Test func removedShortcutHasNoDescriptionUntilReset() {
        let manager = HotkeyManager(backend: backend)
        backend.setShortcut(nil, for: .clearDrawings)
        manager.reload()
        #expect(manager.shortcutDescription(for: .clearDrawings) == nil)
        manager.resetToDefaults()
        #expect(manager.shortcutDescription(for: .clearDrawings)?.contains("⌥⌘") == true)
    }
}
