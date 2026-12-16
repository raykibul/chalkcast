import Foundation

/// How much room is left for a recording that is already running (spec 6.6).
public enum DiskSpaceLevel: Sendable, Equatable {
    case ok
    /// Below 500 MB: warn the teacher.
    case low
    /// Below 200 MB: stop and save now.
    case critical
}

/// A change of `DiskSpaceLevel` during recording, with the free bytes that caused it.
public enum DiskSpaceEvent: Sendable, Equatable {
    /// Show a warning; recording continues.
    case low(freeBytes: Int64)
    /// Stop and save the recording.
    case critical(freeBytes: Int64)
    /// Space was freed up again; remove the warning.
    case recovered(freeBytes: Int64)
    /// The drive with the library folder is gone. Says nothing about space, so keep any warning. When the drive
    /// returns, one of the other events follows.
    case volumeMissing
}

public enum DiskSpaceError: Error {
    /// The folder is on a drive that is not connected.
    case volumeMissing
}

/// Checks free space on the volume that holds the library folder.
public final class DiskSpaceMonitor: Sendable {
    /// Decimal units, so the numbers match what Finder shows.
    public static let minimumToStart: Int64 = 2_000_000_000
    public static let warningThreshold: Int64 = 500_000_000
    public static let stopThreshold: Int64 = 200_000_000

    private let readFreeBytes: @Sendable (URL) throws -> Int64

    /// `freeBytes` is replaceable for tests.
    public init(freeBytes: @escaping @Sendable (URL) throws -> Int64 = { try DiskSpaceMonitor.freeBytes(at: $0) }) {
        readFreeBytes = freeBytes
    }

    public static func level(freeBytes: Int64) -> DiskSpaceLevel {
        if freeBytes < stopThreshold { return .critical }
        if freeBytes < warningThreshold { return .low }
        return .ok
    }

    public static func canStartRecording(freeBytes: Int64) -> Bool { freeBytes >= minimumToStart }

    /// Free bytes on the volume containing `url`. The folder itself does not have to exist yet, but its drive has to
    /// be mounted: otherwise this throws `DiskSpaceError.volumeMissing`, and recording must not start.
    public static func freeBytes(at url: URL) throws -> Int64 {
        var folder = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" {
            // A link to nowhere: its target, not the folder around it, is where files would go.
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path)) != nil {
                throw DiskSpaceError.volumeMissing
            }
            folder.deleteLastPathComponent()
        }
        if try isPlaceOfMissingDrive(folder) { throw DiskSpaceError.volumeMissing }
        let values = try folder.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        // "Important usage" counts space macOS will purge for us, but reads 0 on volumes without that feature
        // (exFAT sticks, network drives), where the plain number is right.
        let candidates = [
            values.volumeAvailableCapacityForImportantUsage, values.volumeAvailableCapacity.map(Int64.init),
        ].compactMap(\.self)
        guard let free = candidates.max() else { throw CocoaError(.fileReadUnknown) }
        return free
    }

    /// Whether an existing folder is `/Volumes`, or a folder in it that is not a mounted drive. Both are really on the
    /// startup disk, so its free space would be reported for the missing drive.
    private static func isPlaceOfMissingDrive(_ folder: URL) throws -> Bool {
        let volumes = URL(filePath: "/Volumes")
        let path = folder.resolvingSymlinksInPath().path.lowercased()
        guard path == "/volumes" || path.hasPrefix("/volumes/") else { return false }
        func volume(of url: URL) throws -> NSObject? {
            try url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        }
        return try volume(of: folder) == volume(of: volumes)
    }

    /// Checks at once and then every `interval`, reporting only changes of level; starting below a threshold
    /// counts as a change. A missing drive is reported once; any other failed check is skipped. Ends when the consuming task is cancelled or the stream
    /// is dropped.
    public func events(for url: URL, interval: Duration = .seconds(30)) -> AsyncStream<DiskSpaceEvent> {
        AsyncStream { continuation in
            let task = Task { [readFreeBytes] in
                var level = DiskSpaceLevel.ok
                var isMissing = false
                while !Task.isCancelled {
                    do {
                        let free = try readFreeBytes(url)
                        let newLevel = Self.level(freeBytes: free)
                        if newLevel != level || isMissing {
                            level = newLevel
                            isMissing = false
                            continuation.yield(Self.event(for: newLevel, freeBytes: free))
                        }
                    } catch DiskSpaceError.volumeMissing {
                        if !isMissing { continuation.yield(.volumeMissing) }
                        isMissing = true
                    } catch {
                        log.error("Free space check failed, code \((error as NSError).code)")
                    }
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func event(for level: DiskSpaceLevel, freeBytes: Int64) -> DiskSpaceEvent {
        switch level {
        case .ok: .recovered(freeBytes: freeBytes)
        case .low: .low(freeBytes: freeBytes)
        case .critical: .critical(freeBytes: freeBytes)
        }
    }
}
