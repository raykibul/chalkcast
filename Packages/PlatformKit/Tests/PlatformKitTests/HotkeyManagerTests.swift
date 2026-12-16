import KeyboardShortcuts
import Testing

@testable import PlatformKit

/// Behaves like the package: storing a shortcut registers it, even without a handler, and changing one action's
/// shortcut unregisters the old combination for every action.
@MainActor
private final class FakeHotkeyBackend: HotkeyBackend {
    var stored = Dictionary(uniqueKeysWithValues: HotkeyAction.allCases.map { ($0, $0.defaultShortcut) })
    var handlers: [HotkeyAction: @MainActor () -> Void] = [:]
    var registered = Set(HotkeyAction.allCases.map(\.defaultShortcut))

    func shortcut(for action: HotkeyAction) -> KeyboardShortcuts.Shortcut? { stored[action] }
    func setShortcut(_ shortcut: KeyboardShortcuts.Shortcut?, for action: HotkeyAction) {
        if let old = stored[action] { registered.remove(old) }
        stored[action] = shortcut
        if let shortcut { registered.insert(shortcut) }
    }
    func setHandler(for action: HotkeyAction, _ handler: @escaping @MainActor () -> Void) {
        handlers[action] = handler
    }
    func activateOnly(_ actions: Set<HotkeyAction>) {
        registered.subtract(HotkeyAction.allCases.filter { !actions.contains($0) }.compactMap { stored[$0] })
        registered.formUnion(actions.compactMap { stored[$0] })
    }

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

    @Test func inMemoryManagerTriggersHandlersAndHasTheDefaults() {
        let manager = HotkeyManager.inMemory()
        var count = 0
        manager.trigger(.toggleDraw)
        manager.setHandler(for: .toggleDraw) { count += 1 }
        manager.trigger(.toggleDraw)
        manager.trigger(.toggleCamera)
        #expect(count == 1)
        #expect(manager.shortcutDescription(for: .toggleDraw) == "⌥⌘D")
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

    @Test func onlyActionsWithAHandlerTakeTheirShortcut() {
        let manager = HotkeyManager(backend: backend)
        #expect(backend.registered.isEmpty)
        manager.setHandler(for: .togglePause) {}
        #expect(backend.registered == [HotkeyAction.togglePause.defaultShortcut])
        manager.resetToDefaults()
        #expect(backend.registered == [HotkeyAction.togglePause.defaultShortcut])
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
