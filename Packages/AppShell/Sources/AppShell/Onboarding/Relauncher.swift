import AppKit

/// Opens the app again once this process is gone, because macOS applies the screen recording permission only to a newly
/// started app.
enum Relauncher {
    /// `$0` is the process to wait for, the rest is the command to run.
    static let script = "while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; exec \"$@\""

    /// Passes on the launch options: without them a sandboxed test run would come back working on the user's data.
    static func openArguments(app: URL, arguments: [String]) -> [String] {
        let options = Array(arguments.dropFirst())
        return ["/usr/bin/open", "-n", app.path] + (options.isEmpty ? [] : ["--args"] + options)
    }

    static func waiter(for process: Int32, thenRun command: [String]) -> Process {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = ["-c", script, "\(process)"] + command
        return waiter
    }

    static func schedule() throws {
        let command = openArguments(app: Bundle.main.bundleURL, arguments: CommandLine.arguments)
        try waiter(for: ProcessInfo.processInfo.processIdentifier, thenRun: command).run()
    }
}
