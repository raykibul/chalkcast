import AppKit

/// The one way to quit. `NSApp.terminate` is not safe to call directly, because quitting waits for features to finish:
/// from a `Task` or `DispatchQueue.main` it would block the queue that has to answer, and a second call while the first
/// one waits would quit at once, in the middle of saving.
@MainActor
final class QuitController {
    private enum Phase { case running, requested, preparing }

    private var phase = Phase.running
    /// Open the app again after this quit. Forgotten as soon as the quit does not happen.
    private(set) var reopens = false
    private let mayStart: @MainActor () -> Bool
    private let isSystemGoingDown: @MainActor () -> Bool
    private let prepare: @MainActor () async -> Bool
    private let remind: @MainActor () -> Void
    private let terminate: @MainActor () -> Void

    /// `mayStart` can refuse a quit before anything is prepared, and call `quit` later, when its question was answered.
    /// Nothing waits meanwhile, so it can't hold up logging out, about which it is not asked. `remind` is called when the
    /// user asks to quit again while `prepare` is waiting, perhaps for an answer.
    init(
        mayStart: @escaping @MainActor () -> Bool = { true },
        isSystemGoingDown: @escaping @MainActor () -> Bool = { QuitReason.current != nil },
        prepare: @escaping @MainActor () async -> Bool,
        remind: @escaping @MainActor () -> Void = {},
        terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.mayStart = mayStart
        self.isSystemGoingDown = isSystemGoingDown
        self.prepare = prepare
        self.remind = remind
        self.terminate = terminate
    }

    /// Safe from a `Task` or `DispatchQueue.main`, and any number of times. The exception is a dialog that such code
    /// opened with `runModal()`: it blocks the main queue, so the app quits only after the dialog was answered.
    func quit(reopening: Bool = false) {
        if phase == .preparing { remind() }
        guard phase == .running else { return }
        phase = .requested
        reopens = reopening
        // Runs straight from the run loop, so the main queue stays free while `terminate` waits.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                // A request from outside, such as logging out, may have come first.
                guard self.phase == .requested else { return }
                self.terminate()
            }
        }
    }

    /// For `applicationShouldTerminate`. `reply` is called once every feature is ready, or one has refused.
    func shouldTerminate(reply: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply {
        guard phase != .preparing else {
            remind()
            return .terminateCancel
        }
        // Somebody else asked, such as the Dock.
        if phase == .running || isSystemGoingDown() { reopens = false }
        guard isSystemGoingDown() || mayStart() else {
            phase = .running
            // Whoever asks has read it by now, and passes it to `quit` again.
            reopens = false
            return .terminateCancel
        }
        phase = .preparing
        Task {
            let isReady = await prepare()
            if !isReady {
                phase = .running
                reopens = false
            }
            reply(isReady)
        }
        return .terminateLater
    }
}

/// Why macOS asks the app to quit, if it does so to log out, restart or shut down. Cancelling that, or asking something
/// first, would hold up the whole Mac.
enum QuitReason {
    case logOut
    case restart
    case shutDown

    @MainActor static var current: QuitReason? {
        NSAppleEventManager.shared().currentAppleEvent.flatMap(QuitReason.init)
    }

    init?(_ event: NSAppleEventDescriptor) {
        guard event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication),
            let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))
        else { return nil }
        switch Int(reason.typeCodeValue) {
        case Int(kAELogOut), Int(kAEReallyLogOut): self = .logOut
        case Int(kAEShowRestartDialog), Int(kAERestart): self = .restart
        case Int(kAEShowShutdownDialog), Int(kAEShutDown): self = .shutDown
        default: return nil
        }
    }
}
