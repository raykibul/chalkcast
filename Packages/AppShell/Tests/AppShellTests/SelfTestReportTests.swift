import AppKit
import Foundation
import Synchronization
import Testing

@testable import AppShell

@Suite struct SelfTestReportTests {
    @Test func aSkippedStepDoesNotCountAsPassed() throws {
        let sandbox = try Sandbox()
        let report = SelfTestReport(folder: sandbox.folder) {}
        report.add(.init(feature: "Library", name: "typing", reason: "the app was not activated"))
        #expect(report.finish(isComplete: true) == 1)
        let written = try String(contentsOf: sandbox.folder.appending(path: "report.json"), encoding: .utf8)
        #expect(written.contains("\"skipped\" : [") && written.contains("typing"))
        #expect(written.contains("\"checks\" : ["))
        report.add(.init(feature: "Library", name: "opens", passed: true, detail: ""))
        #expect(report.finish(isComplete: true) == 0)
    }

    @Test func everyFeatureHasItsOwnTimeLimit() async throws {
        let sandbox = try Sandbox()
        let quits = Atomic(0)
        let report = SelfTestReport(folder: sandbox.folder) { quits.add(1, ordering: .relaxed) }
        report.limit("First", to: 0.05)
        report.limit("Second", to: 60)
        try await Task.sleep(for: .milliseconds(200))
        #expect(quits.load(ordering: .relaxed) == 0)
        report.limit("Third", to: 0.05)
        #expect(await eventually { quits.load(ordering: .relaxed) == 1 })
        let written = try String(contentsOf: sandbox.folder.appending(path: "report.json"), encoding: .utf8)
        #expect(written.contains("Third") && !written.contains("First"))
    }
}

@MainActor
@Suite struct SnapshotTests {
    @Test(arguments: [(NSAppearance.Name.aqua, false), (.darkAqua, true)])
    func aTransparentPictureGetsTheWindowsBackground(appearance: NSAppearance.Name, isDark: Bool) throws {
        let empty = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 4,
                pixelsHigh: 4,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )?.cgImage
        )
        let image = try #require(empty.onWindowBackground(in: appearance))
        let color = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 2, y: 2))
        #expect(color.alphaComponent == 1)
        #expect((color.brightnessComponent < 0.5) == isDark)
    }
}
