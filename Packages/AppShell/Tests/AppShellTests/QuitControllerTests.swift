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
