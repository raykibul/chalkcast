import AppKit

/// Questions and messages as sheets on a window.
@MainActor
struct Prompt {
    struct Choice: Equatable {
        var title: String
        /// Loses something for good.
        var isDestructive = false
    }

    struct Question {
        var title: String
        var message: String
        var choices: [Choice]
    }

    let questions: OpenQuestions
    /// Makes room for the sheet, which the drawing overlay or a whiteboard may cover.
    let uncoverWindows: () -> Void
    /// Answers instead of the user, in tests.
    var answer: ((Question) -> Int)?

    /// Returns the index of the chosen button. The first is the default unless it is destructive; one called "Cancel"
    /// answers to Escape. Always a sheet: `runModal()` would keep the app from quitting.
    func ask(_ title: String, _ message: String, choices: [Choice], on window: NSWindow) async -> Int {
        if let answer { return answer(Question(title: title, message: message, choices: choices)) }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for choice in choices {
            let button = alert.addButton(withTitle: choice.title)
            button.hasDestructiveAction = choice.isDestructive
            // What can't be undone takes a deliberate click, not a stray Return.
            if choice.isDestructive { button.keyEquivalent = "" }
        }
        uncoverWindows()
        questions.begin(on: window)
        let response = await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
        questions.end(on: window)
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    func tell(_ title: String, _ reason: String, on window: NSWindow) async {
        _ = await ask(title, reason, choices: [Choice(title: "OK")], on: window)
    }
}
