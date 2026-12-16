import Foundation
import Synchronization

/// Results of a self-test run, written to `report.json` after every step, so that a crash leaves what came before it.
final class SelfTestReport: Sendable {
    struct Check: Codable, Sendable {
        var feature: String
        var name: String
        var passed: Bool
        var detail: String
    }

    struct Contents: Codable, Sendable {
        /// False while running, and for good after a crash, a timeout or an early quit.
        var isComplete = false
        var checks: [Check] = []
        var images: [String] = []

        var passed: Bool { isComplete && !checks.isEmpty && checks.allSatisfy(\.passed) }
        var exitCode: Int32 { passed ? 0 : 1 }
    }

    private let folder: URL
    private let contents = Mutex(Contents())

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        contents.withLock { write(&$0) }
    }

    func add(_ check: Check) {
        contents.withLock {
            $0.checks.append(check)
            write(&$0)
        }
    }

    func save(_ png: Data, as name: String) {
        do {
            try png.write(to: folder.appending(path: name))
            contents.withLock { $0.images.append(name) }
        } catch {
            add(.init(feature: "Report", name: name, passed: false, detail: "cannot be written"))
        }
    }

    /// Returns the exit code.
    func finish(isComplete: Bool) -> Int32 {
        contents.withLock {
            $0.isComplete = isComplete
            write(&$0)
            return $0.exitCode
        }
    }

    /// Ends the process even when the main thread hangs, so a test never leaves an overlay on the screen.
    func startWatchdog(after seconds: TimeInterval) {
        Thread.detachNewThread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            add(.init(feature: "Report", name: "finished in time", passed: false, detail: "stopped after \(seconds) s"))
            _exit(2)
        }
    }

    private func write(_ contents: inout Contents) {
        struct File: Encodable {
            var passed: Bool
            var exitCode: Int32
            var contents: Contents
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let file = File(passed: contents.passed, exitCode: contents.exitCode, contents: contents)
        try? encoder.encode(file).write(to: folder.appending(path: "report.json"), options: .atomic)
    }
}
