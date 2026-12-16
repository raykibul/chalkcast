import AppKit

/// The one way to quit. `NSApp.terminate` is not safe to call directly, because quitting waits for features to finish:
/// from a `Task` or `DispatchQueue.main` it would block the queue that has to answer, and a second call while the first
/// one waits would quit at once, in the middle of saving.
@MainActor
final class QuitController {
    private enum Phase { case running, requested, preparing }

    private var phase = Phase.running
    private let prepare: @MainActor () async -> Bool
    private let remind: @MainActor () -> Void
    private let terminate: @MainActor () -> Void

    /// `remind` is called when the user asks to quit again while `prepare` is waiting, perhaps for an answer.
    init(
        prepare: @escaping @MainActor () async -> Bool,
        remind: @escaping @MainActor () -> Void = {},
        terminate: @escaping @MainActor () -> Void = { NSApp.terminate(nil) }
    ) {
        self.prepare = prepare
        self.remind = remind
        self.terminate = terminate
    }

    /// Safe from a `Task` or `DispatchQueue.main`, and any number of times. The exception is a dialog that such code
    /// opened with `runModal()`: it blocks the main queue, so the app quits only after the dialog was answered.
    func quit() {
        if phase == .preparing { remind() }
        guard phase == .running else { return }
        phase = .requested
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
        phase = .preparing
        Task {
            let isReady = await prepare()
            if !isReady { phase = .running }
            reply(isReady)
        }
        return .terminateLater
    }
}
