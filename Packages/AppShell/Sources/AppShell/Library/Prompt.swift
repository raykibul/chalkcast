import AppKit

/// Questions and messages as sheets on a window, kept out of recordings like the window itself.
@MainActor
struct Prompt {
    struct Choice {
        var title: String
        /// Loses something for good.
        var isDestructive = false
    }

    let services: AppServices

    private var exclusions: CaptureExclusions { services.captureExclusions }

    /// Returns the index of the chosen button. The first is the default unless it is destructive; one called "Cancel" answers to Escape.
    func ask(_ title: String, _ message: String, choices: [Choice], on window: NSWindow?) async -> Int {
        services.annotation.uncoverWindows()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            button.hasDestructiveAction = choice.isDestructive
            // What can't be undone takes a deliberate click, not a stray Return.
            if choice.isDestructive { button.keyEquivalent = "" }
        }
        guard let window else {
            NSApp.activate()
            return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        }
        show(window)
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            if alert.window.windowNumber > 0 { exclusions.add(alert.window) }
        }
        exclusions.remove(alert.window)
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    func tell(_ title: String, _ error: any Error, on window: NSWindow?) async {
        _ = await ask(title, error.localizedDescription, choices: [Choice(title: "OK")], on: window)
    }

    private func show(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
    }
}
