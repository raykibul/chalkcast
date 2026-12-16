import Foundation
import ServiceManagement
import Testing

@testable import PlatformKit

struct DiagnosticsTests {
    @Test(arguments: [
        "Saved /Users/anna/Movies/Chalkcast/2026-01-01 09.30 – My secret lesson.mp4",
        "Saved file:///Users/anna/My%20secret%20lesson.mov",
        "Open ~/My secret lesson",
        "path=/Volumes/My secret lesson",
        "Cannot open My secret lesson, part 2: intro.MP4",
        "The file “My secret lesson” couldn’t be opened.",
        "Error Domain=NSCocoaErrorDomain Code=4 \"The file “My secret lesson.mp4” doesn’t exist.\"",
        "Two lines\n/Users/anna/My secret lesson",
    ])
    func namesAndPathsAreRemoved(message: String) {
        let redacted = Diagnostics.redact(message)
        #expect(!redacted.localizedCaseInsensitiveContains("secret"))
        #expect(!redacted.localizedCaseInsensitiveContains("lesson"))
        #expect(!redacted.contains("anna"))
    }

    @Test(arguments: [
        "Writer failed, code -11823", "30/60 fps and/or 1920x1080", "Update from https://example.com/feed",
    ])
    func ordinaryMessagesAreUntouched(message: String) {
        #expect(Diagnostics.redact(message) == message)
    }

    @Test func errorCodesSurviveRedaction() {
        #expect(Diagnostics.redact("Domain=X Code=4 \"The file “a.mp4”\"") == "Domain=X Code=4 <redacted>")
    }

    @Test func onlyTheNewestLinesAreKept() {
        let entries = (0..<600).map {
            Diagnostics.Entry(date: .now, level: "info", category: "Test", message: "line \($0)")
        }
        let text = Diagnostics.format(header: "header", entries: entries)
        #expect(text.hasPrefix("header\n\n"))
        #expect(!text.contains("line 99\n"))
        #expect(text.contains("line 100\n"))
        #expect(text.hasSuffix("line 599"))
    }

    @Test func reportAlwaysStartsWithVersions() async {
        let report = await Diagnostics.report(since: .seconds(60))
        #expect(report.hasPrefix("Chalkcast "))
        #expect(report.contains("\nmacOS Version "))
    }

    /// Skipped where macOS refuses to read the log, as seen on a standard (non-admin) account.
    @Test(
        .enabled("macOS does not let this account read the log") {
            (try? Diagnostics.recentEntries(since: .now)) != nil
        }
    )
    func reportContainsOurOwnLogLines() async {
        let marker = Int.random(in: 1_000_000...9_999_999)
        log.error("Diagnostics test marker \(marker)")
        let report = await Diagnostics.report(since: .seconds(60))
        #expect(report.contains("error [PlatformKit] Diagnostics test marker \(marker)"))
    }
}

@Test func loginItemStatusMapping() {
    #expect(LaunchAtLogin.Status(.enabled) == .enabled)
    #expect(LaunchAtLogin.Status(.requiresApproval) == .requiresApproval)
    #expect(LaunchAtLogin.Status(.notRegistered) == .disabled)
    #expect(LaunchAtLogin.Status(.notFound) == .disabled)
}
