import Carbon.HIToolbox
import KeyboardShortcuts

/// The shortcuts listed in System Settings > Keyboard > Keyboard Shortcuts that are turned on.
enum SystemShortcuts {
    @MainActor
    static func enabled() -> Set<KeyboardShortcuts.Shortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
            let entries = list?.takeRetainedValue() as? [[String: Any]]
        else {
            log.error("Cannot read the system's shortcuts")
            return []
        }
        return Set(entries.compactMap(shortcut))
    }

    static func shortcut(_ entry: [String: Any]) -> KeyboardShortcuts.Shortcut? {
        guard entry[kHISymbolicHotKeyEnabled] as? Bool == true,
            let keyCode = entry[kHISymbolicHotKeyCode] as? Int, keyCode != 0xFFFF,
            let modifiers = entry[kHISymbolicHotKeyModifiers] as? Int
        else { return nil }
        // Function and arrow keys always carry the Fn flag. On other keys it means that Fn itself must be held.
        let fnFlag = 1 << 17
        let hasImpliedFn = keyCode >= kVK_F5 || [kVK_F17, kVK_F18, kVK_F19, kVK_F20].contains(keyCode)
        guard modifiers & fnFlag == 0 || hasImpliedFn else { return nil }
        return .init(
            carbonKeyCode: keyCode,
            carbonModifiers: modifiers & (cmdKey | optionKey | controlKey | shiftKey)
        )
    }
}
