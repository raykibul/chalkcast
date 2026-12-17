import AppKit
import Testing

@testable import AppShell

@MainActor
@Suite struct QuitControllerTests {
    private final class Log {
        var preparations = 0
        var terminations = 0
        var replies: [Bool] = []
        var isReady = true
        var mayQuit = false
        var questions = 0
        /// What `reopens` was when the question was asked.
        var reopened: [Bool] = []
        var controller: QuitController?
        var isLoggingOut = false
        var terminate: @MainActor () -> Void = {}
    }

    private func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Behaves like AppKit: `terminate` asks the delegate.
    private func makeController(_ log: Log) -> QuitController {
        var controller: QuitController?
        let made = QuitController {
            log.preparations += 1
            try? await Task.sleep(for: .milliseconds(30))
            return log.isReady
        } terminate: {
            log.terminations += 1
            _ = controller?.shouldTerminate { log.replies.append($0) }
        }
        controller = made
        return made
    }

    @Test func severalRequestsPrepareAndQuitOnce() async {
        let log = Log()
        let controller = makeController(log)
        controller.quit()
        controller.quit()
        await wait { log.preparations == 1 }
        controller.quit()
        await wait { !log.replies.isEmpty }
        #expect(log.replies == [true])
        #expect(log.terminations == 1)
    }

    @Test func refusingAllowsALaterQuit() async {
        let log = Log()
        let controller = makeController(log)
        log.isReady = false
        controller.quit()
        await wait { log.replies == [false] }
        log.isReady = true
        controller.quit()
        await wait { log.replies.count == 2 }
        #expect(log.replies == [false, true])
    }

    @Test func aRequestFromOutsideOvertakesOurs() async {
        let log = Log()
        let controller = makeController(log)
        controller.quit()
        let reply = controller.shouldTerminate { log.replies.append($0) }
        #expect(reply == .terminateLater)
        await wait { !log.replies.isEmpty }
        #expect(log.terminations == 0)
        #expect(log.preparations == 1)
    }

    @Test func aQuestionHoldsNothingUpAndLoggingOutIsNotAsked() async {
        let log = Log()
        let controller = QuitController(
            mayStart: {
                log.questions += 1
                if let controller = log.controller { log.reopened.append(controller.reopens) }
                return log.mayQuit
            },
            isSystemGoingDown: { log.isLoggingOut },
            prepare: {
                log.preparations += 1
                return log.isReady
            },
            terminate: { log.terminate() }
        )
        log.terminate = { [unowned controller] in _ = controller.shouldTerminate { log.replies.append($0) } }
        log.controller = controller
        defer { log.controller = nil }
        controller.quit(reopening: true)
        #expect(controller.reopens)
        await wait { log.questions == 1 }
        #expect(log.preparations == 0 && log.replies.isEmpty)
        // "Keep Recording" is not told to anybody, so it must be forgotten already.
        #expect(log.reopened == [true] && !controller.reopens)
        controller.quit()
        await wait { log.questions == 2 }

        log.isLoggingOut = true
        controller.quit(reopening: true)
        await wait { log.replies == [true] }
        #expect(log.questions == 2 && !controller.reopens)

        // And from the Dock, which does not go through `quit`.
        let other = QuitController(mayStart: { log.mayQuit }, isSystemGoingDown: { false }, prepare: { true })
        #expect(other.shouldTerminate { _ in } == .terminateCancel)
        log.mayQuit = true
        #expect(other.shouldTerminate { _ in } == .terminateLater)
    }

    @Test func aRefusedQuitForgetsToReopen() async {
        let log = Log()
        let controller = makeController(log)
        log.isReady = false
        controller.quit(reopening: true)
        await wait { log.replies == [false] }
        #expect(!controller.reopens)
    }

    @Test(arguments: [
        (Int(kAELogOut), QuitReason.logOut), (Int(kAEReallyLogOut), .logOut), (Int(kAERestart), .restart),
        (Int(kAEShowRestartDialog), .restart), (Int(kAEShutDown), .shutDown), (Int(kAEShowShutdownDialog), .shutDown),
        (Int(kAEQuitAll), nil),
    ])
    func theReasonToQuitIsRead(code: Int, reason: QuitReason?) {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEQuitApplication),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        #expect(QuitReason(event) == nil)
        event.setAttribute(NSAppleEventDescriptor(typeCode: OSType(code)), forKeyword: AEKeyword(kAEQuitReason))
        #expect(QuitReason(event) == reason)
        event.setAttribute(NSAppleEventDescriptor(enumCode: OSType(code)), forKeyword: AEKeyword(kAEQuitReason))
        #expect(QuitReason(event) == reason)
    }

    @Test func quittingAgainRemindsOfAnOpenQuestion() async {
        var reminders = 0
        var answer: CheckedContinuation<Bool, Never>?
        let controller = QuitController {
            await withCheckedContinuation { answer = $0 }
        } remind: {
            reminders += 1
        } terminate: {
        }
        var replies: [Bool] = []
        _ = controller.shouldTerminate { replies.append($0) }
        await wait { answer != nil }
        controller.quit()
        #expect(reminders == 1)
        #expect(controller.shouldTerminate { replies.append($0) } == .terminateCancel)
        #expect(reminders == 2)
        answer?.resume(returning: false)
        await wait { !replies.isEmpty }
        #expect(replies == [false])
    }
}
