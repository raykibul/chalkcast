import Foundation
import OSLog

/// Text for the "Copy diagnostics" button (spec 13).
public enum Diagnostics {
    struct Entry: Equatable {
        var date: Date
        var level: String
        var category: String
        var message: String
    }

    static let maximumLines = 500

    /// App and macOS version plus this launch's recent log lines from Chalkcast's own modules.
    ///
    /// Earlier launches are not included: macOS lets an app read only its own process's log. Paths, file names and
    /// quoted text are removed as a safety net; modules must still not log them. Reading can take a moment and
    /// happens off the main thread.
    ///
    /// macOS does not let every account read the log; the report then says so and has only the versions.
    public static func report(since duration: Duration = .seconds(3600)) async -> String {
        let start = Date(timeIntervalSinceNow: -TimeInterval(duration.components.seconds))
        do {
            return format(header: header(), entries: try recentEntries(since: start))
        } catch {
            return header() + "\n\nNo log lines: macOS did not let Chalkcast read its log on this Mac."
        }
    }

    static func header(bundle: Bundle = .main, processInfo: ProcessInfo = .processInfo) -> String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        #if arch(arm64)
            let architecture = "Apple silicon"
        #else
            let architecture = "Intel"
        #endif
        return """
            Chalkcast \(version) (\(build))
            macOS \(processInfo.operatingSystemVersionString), \(architecture)
            """
    }

    static func format(header: String, entries: [Entry]) -> String {
        let lines = entries.suffix(maximumLines).map { entry in
            "\(entry.date.formatted(.iso8601)) \(entry.level) [\(entry.category)] \(redact(entry.message))"
        }
        return header + "\n\n" + (lines.isEmpty ? "No recent log lines." : lines.joined(separator: "\n"))
    }

    /// Removes anything that could name a lesson. Prefers losing detail over leaking a name, since titles can
    /// contain spaces and punctuation that make the exact end of a file name unknowable.
    static func redact(_ message: String) -> String {
        let rules = [
            // System error texts put file names in quotes.
            (#""[^"]*"|“[^”]*”"#, "<redacted>"),
            // From the start of a path to the end of the message.
            (#"(?:file:|~/|(?<![^\s'(\[{=:,<])/[^\s/]).*$"#, "<path>"),
            (#"(?i)^.*\.(?:mp4|mov|m4v|m4a|png|jpe?g|heic|srt|vtt|json)\b"#, "<file>"),
        ]
        return rules.reduce(message.split(whereSeparator: \.isNewline).joined(separator: " ")) { text, rule in
            text.replacingOccurrences(of: rule.0, with: rule.1, options: .regularExpression)
        }
    }

    static func recentEntries(since start: Date) throws -> [Entry] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let found = try store.getEntries(
            at: store.position(date: start),
            matching: NSPredicate(format: "subsystem == %@", logSubsystem)
        )
        return found.compactMap { $0 as? OSLogEntryLog }
            .filter { $0.date >= start }
            .map { Entry(date: $0.date, level: name(of: $0.level), category: $0.category, message: $0.composedMessage) }
    }

    private static func name(of level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        case .undefined: "log"
        @unknown default: "log"
        }
    }
}
