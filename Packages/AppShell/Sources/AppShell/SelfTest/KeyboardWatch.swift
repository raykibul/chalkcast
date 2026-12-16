import AppKit

/// Tells a canvas that never got the keyboard from one that lost it to another app, which any app on this Mac can cause
/// at any moment, for example by being launched. The app in front does not tell: it can stay the same.
@MainActor
final class KeyboardWatch {
    enum Result { case canvasHasIt, canvasNeverHadIt, otherAppTookIt }

    /// The window of ours that got the keyboard last.
    private weak var last: NSWindow?
    private var observer: (any NSObjectProtocol)?

    init() {
        last = NSApp?.keyWindow
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let window = notification.object as? NSWindow
            MainActor.assumeIsolated { self?.last = window }
        }
    }

    isolated deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// `now` is the key window of this app.
    func result(now: NSWindow?) -> Result {
        if let now { return now is CanvasPanel ? .canvasHasIt : .canvasNeverHadIt }
        return last is CanvasPanel ? .otherAppTookIt : .canvasNeverHadIt
    }
}
