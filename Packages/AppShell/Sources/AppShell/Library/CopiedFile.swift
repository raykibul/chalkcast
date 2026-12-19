import AppKit

/// A file the app put on the clipboard by itself. When the file gets a new name it is put there again under that name,
/// unless something else was copied since.
@MainActor
final class CopiedFile {
    private var copied: (url: URL, pasteboard: NSPasteboard, changeCount: Int)?

    /// Replaces what is on the clipboard by the file itself, ready to paste in Finder, Mail or a chat.
    @discardableResult
    func copy(_ url: URL, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        guard pasteboard.writeObjects([url as NSURL]) else {
            copied = nil
            return false
        }
        copied = (url, pasteboard, pasteboard.changeCount)
        return true
    }

    /// Call it after the file was renamed or moved.
    func moved(from old: URL, to new: URL) {
        guard let copied, copied.url == old, old != new, copied.pasteboard.changeCount == copied.changeCount else {
            return
        }
        copy(new, to: copied.pasteboard)
    }
}
