import Foundation
import Testing
import os

@testable import PlatformKit

struct DiskSpaceMonitorTests {
    @Test(arguments: [
        (Int64(500_000_000), DiskSpaceLevel.ok), (499_999_999, .low), (200_000_000, .low), (199_999_999, .critical),
        (0, .critical),
    ])
    func levels(free: Int64, expected: DiskSpaceLevel) {
        #expect(DiskSpaceMonitor.level(freeBytes: free) == expected)
    }

    @Test func startingNeedsTwoGigabytes() {
        #expect(DiskSpaceMonitor.canStartRecording(freeBytes: 2_000_000_000))
        #expect(!DiskSpaceMonitor.canStartRecording(freeBytes: 1_999_999_999))
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsEachChangeOnceAndSkipsFailedChecks() async {
        // nil = the check throws. The last value repeats.
        let readings = OSAllocatedUnfairLock<[Int64?]>(
            initialState: [3_000_000_000, 400_000_000, nil, 390_000_000, 900_000_000, 100_000_000, 450_000_000])
        let monitor = DiskSpaceMonitor { _ in
            let next = readings.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            guard let next else { throw CocoaError(.fileReadUnknown) }
            return next
        }
        var events: [DiskSpaceEvent] = []
        for await event in monitor.events(for: URL(filePath: "/"), interval: .milliseconds(1)) {
            events.append(event)
            if events.count == 4 { break }
        }
        #expect(
            events == [
                .low(freeBytes: 400_000_000), .recovered(freeBytes: 900_000_000), .critical(freeBytes: 100_000_000),
                .low(freeBytes: 450_000_000),
            ]
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func missingDriveIsReportedOnceAndDoesNotClearTheWarning() async {
        // nil = the drive is missing. The last value repeats.
        let readings = OSAllocatedUnfairLock<[Int64?]>(initialState: [
            400_000_000, nil, nil, 400_000_000, nil, 900_000_000,
        ])
        let monitor = DiskSpaceMonitor { _ in
            let next = readings.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            guard let next else { throw DiskSpaceError.volumeMissing }
            return next
        }
        var events: [DiskSpaceEvent] = []
        for await event in monitor.events(for: URL(filePath: "/"), interval: .milliseconds(1)) {
            events.append(event)
            if events.count == 5 { break }
        }
        #expect(
            events == [
                .low(freeBytes: 400_000_000), .volumeMissing, .low(freeBytes: 400_000_000), .volumeMissing,
                .recovered(freeBytes: 900_000_000),
            ]
        )
    }

    @Test func folderOnAMissingDriveIsAnError() {
        #expect(throws: DiskSpaceError.volumeMissing) {
            try DiskSpaceMonitor.freeBytes(at: URL(filePath: "/Volumes/\(UUID().uuidString)/Chalkcast"))
        }
    }

    @Test func linkToAMissingDriveIsAnError() throws {
        let link = FileManager.default.temporaryDirectory.appending(path: "chalkcast-tests-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: URL(filePath: "/Volumes/\(UUID().uuidString)")
        )
        defer { try? FileManager.default.removeItem(at: link) }
        #expect(throws: DiskSpaceError.volumeMissing) {
            try DiskSpaceMonitor.freeBytes(at: link.appending(path: "Chalkcast"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func checkingStopsWhenNobodyListens() async throws {
        let checks = OSAllocatedUnfairLock(initialState: 0)
        let monitor = DiskSpaceMonitor { _ in
            checks.withLock { $0 += 1 }
            return 0
        }
        for await _ in monitor.events(for: URL(filePath: "/"), interval: .milliseconds(1)) { break }
        try await Task.sleep(for: .milliseconds(50))
        let afterStop = checks.withLock { $0 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(checks.withLock { $0 } == afterStop)
    }

    @Test func readsFreeSpaceForAFolderThatDoesNotExistYet() throws {
        let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/a/b")
        #expect(try DiskSpaceMonitor.freeBytes(at: missing) > 0)
    }
}
