import Carbon.HIToolbox
import KeyboardShortcuts
import Testing

@testable import PlatformKit

/// Behaves like the package: storing a shortcut registers it, even without a handler, and changing one action's
/// shortcut unregisters the old combination for every action.
@MainActor
private final class FakeHotkeyBackend: HotkeyBackend {
    let storesShortcuts = true
    /// What macOS itself uses.
    var system: Set<KeyboardShortcuts.Shortcut> = []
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

    @Test func aClashWithMacOSHasAWayOut() {
        let manager = HotkeyManager.inMemory(clashingWith: [.toggleDraw])
        #expect(manager.isUsedBySystem(.toggleDraw) && !manager.isUsedBySystem(.toggleRecording))
        #expect(manager.alternativeDescription(for: .toggleRecording) == nil)
        #expect(manager.alternativeDescription(for: .toggleDraw) == "⌃⌥⌘D")
        manager.useAlternative(for: .toggleDraw)
        #expect(manager.shortcutDescription(for: .toggleDraw) == "⌃⌥⌘D")
        #expect(!manager.isUsedBySystem(.toggleDraw))
        #expect(manager.alternativeDescription(for: .toggleDraw) == nil)
    }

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

    @Test func systemShortcutsAreReportedUntilTurnedOff() {
        backend.system = [HotkeyAction.toggleDraw.defaultShortcut]
        let manager = HotkeyManager(backend: backend, systemShortcuts: { [backend] in backend.system })
        #expect(manager.isUsedBySystem(.toggleDraw))
        #expect(!manager.isUsedBySystem(.toggleRecording))
        backend.system = []
        manager.refreshSystemShortcuts()
        #expect(!manager.isUsedBySystem(.toggleDraw))
    }

    @Test func systemShortcutEntriesAreRead() {
        func entry(_ key: Int, _ modifiers: Int, enabled: Bool = true) -> [String: Any] {
            [
                kHISymbolicHotKeyEnabled: enabled, kHISymbolicHotKeyCode: key, kHISymbolicHotKeyModifiers: modifiers,
            ]
        }
        let fn = 1 << 17
        let hideDock = HotkeyAction.toggleDraw.defaultShortcut
        #expect(SystemShortcuts.shortcut(entry(kVK_ANSI_D, cmdKey | optionKey)) == hideDock)
        #expect(SystemShortcuts.shortcut(entry(kVK_ANSI_D, cmdKey | optionKey, enabled: false)) == nil)
        #expect(SystemShortcuts.shortcut(entry(0xFFFF, 0)) == nil)
        #expect(SystemShortcuts.shortcut(entry(kVK_F11, fn)) == .init(.f11))
        #expect(SystemShortcuts.shortcut(entry(kVK_ANSI_F, controlKey | fn)) == nil)
    }

    @Test func menuShortcutMatchesTheStoredOne() {
        let shortcut = HotkeyManager(backend: backend).keyboardShortcut(for: .toggleDraw)
        #expect(shortcut?.key == "d")
        #expect(shortcut?.modifiers == [.command, .option])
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
