import AVFoundation

/// A recording that was cut short by a crash, a power loss or a full disk.
public struct InterruptedRecording: Sendable, Identifiable, Equatable {
    public var id: URL { url }
    /// The unfinished `.mov` in the library's `.inprogress` folder.
    public var url: URL
    /// File name without extension, "YYYY-MM-DD HH.mm – title".
    public var name: String
    /// When the recording started.
    public var startedAt: Date
    /// Seconds that can be recovered.
    public var duration: TimeInterval
}

/// Finds and repairs recordings that were never finished. Files that are still being written or
/// converted, by this or any other process, are left alone.
public enum RecordingRecovery {
    /// Interrupted recordings with playable content, newest first. Call at launch with the library folder.
    public static func interruptedRecordings(in library: URL) async -> [InterruptedRecording] {
        let folder = RecordingFiles.inProgressFolder(in: library)
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.creationDateKey]
            )) ?? []
        var found: [InterruptedRecording] = []
        for file in files where file.pathExtension == "mov" && !InProgressClaim.isClaimed(file) {
            guard let duration = await playableDuration(of: file) else { continue }
            let created = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            found.append(
                InterruptedRecording(
                    url: file,
                    name: file.deletingPathExtension().lastPathComponent,
                    startedAt: created ?? .distantPast,
                    duration: duration
                )
            )
        }
        return found.sorted { $0.startedAt > $1.startedAt }
    }

    /// Deletes unfinished conversions that were given up or cut short, which nothing else would ever remove. Leaves every
    /// recording alone, and everything that belongs to one being written, converted or recovered by any process. Call at
    /// launch with the library folder.
    @discardableResult
    public static func removeLeftovers(in library: URL) async -> Int {
        RecordingFiles.removeAbandonedConversions(in: library)
    }

    /// Converts the recording to `.mp4` and moves it into `library`, returning where it is now. Falls back to the
    /// `.mov` like a normal stop. On an error the unfinished file stays in place.
    public static func recover(_ recording: InterruptedRecording, into library: URL) async throws -> FinishedRecording {
        try await recover(recording, into: library, remux: convertForSharing)
    }

    static func recover(
        _ recording: InterruptedRecording,
        into library: URL,
        remux: @escaping Remuxer
    ) async throws -> FinishedRecording {
        guard let claim = InProgressClaim.claim(recording.url) else { throw RecordingError.notRecoverable }
        defer { claim.release() }
        guard let length = await playableDuration(of: recording.url) else { throw RecordingError.notRecoverable }
        let limit = RecordingFiles.finishingLimit(bytes: RecordingFiles.size(of: recording.url), secondsToMix: length)
        let url = try await RecordingFiles.publish(recording.url, into: library, by: .now + limit, remux: remux)
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        return FinishedRecording(
            url: url,
            duration: duration,
            videoSize: size ?? .zero,
            statistics: RecordingStatistics()
        )
    }

    /// Deletes an interrupted recording for good. Ask first.
    public static func discard(_ recording: InterruptedRecording) throws {
        guard let claim = InProgressClaim.claim(recording.url) else { throw RecordingError.invalidState }
        defer { claim.release() }
        RecordingFiles.removeConversionLeftovers(of: recording.url)
        try FileManager.default.removeItem(at: recording.url)
    }

    private static func playableDuration(of file: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: file)
        guard let (duration, playable) = try? await asset.load(.duration, .isPlayable), playable,
            duration.seconds > 0, (try? await asset.loadTracks(withMediaType: .video))?.isEmpty == false
        else { return nil }
        return duration.seconds
    }
}
