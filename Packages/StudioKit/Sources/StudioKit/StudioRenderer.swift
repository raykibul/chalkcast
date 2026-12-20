import AVFoundation

/// Turns timelines into something to play or a movie file. Keeps the still movies of pictures in a folder of its
/// own, so a picture is prepared once however often the timeline changes.
@MainActor
public final class StudioRenderer {
    private let cacheFolder: URL
    private var stills: [URL: Task<StillMovie.Made, any Error>] = [:]

    /// `cacheFolder` is created when needed and belongs to this renderer: `removeCache()` deletes it.
    public init(cacheFolder: URL) {
        self.cacheFolder = cacheFolder
    }

    /// For the preview. Throws `StudioError` when a clip can't be read.
    public func preview(_ timeline: StudioTimeline) async throws -> StudioRender {
        let stills = try await prepareStills(for: timeline)
        return try await StudioComposition.build(timeline, stills: stills)
    }

    /// Saves the timeline as an MP4 at `destination`, which must not exist yet. The file appears only once it is
    /// complete. Cancel the calling task to stop; nothing is left behind.
    public func save(_ timeline: StudioTimeline, to destination: URL) async throws {
        let stills = try await prepareStills(for: timeline)
        try await StudioExporter.write(timeline, stills: stills, to: destination)
    }

    /// Deletes the still movies. Call when the studio closes.
    public func removeCache() {
        for task in stills.values { task.cancel() }
        stills = [:]
        try? FileManager.default.removeItem(at: cacheFolder)
    }

    private func prepareStills(for timeline: StudioTimeline) async throws -> [URL: StillMovie.Made] {
        var made: [URL: StillMovie.Made] = [:]
        for clip in timeline.clips where clip.kind == .image && made[clip.url] == nil {
            let task = stillTask(for: clip)
            do {
                made[clip.url] = try await task.value
            } catch {
                // Tried again next time, when the picture may be back.
                if stills[clip.url] == task { stills[clip.url] = nil }
                throw error
            }
        }
        return made
    }

    private func stillTask(for clip: StudioClip) -> Task<StillMovie.Made, any Error> {
        if let task = stills[clip.url] { return task }
        let (folder, image, title) = (cacheFolder, clip.url, clip.title)
        let task = Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "\(UUID().uuidString).mov", directoryHint: .notDirectory)
            return try await StillMovie.write(image: image, title: title, to: file)
        }
        stills[clip.url] = task
        return task
    }
}

/// Writes a timeline to a movie file.
enum StudioExporter {
    static func write(_ timeline: StudioTimeline, stills: [URL: StillMovie.Made], to destination: URL) async throws {
        let render = try await StudioComposition.build(timeline, stills: stills)
        guard
            let session = AVAssetExportSession(
                asset: render.composition,
                presetName: AVAssetExportPresetHighestQuality
            )
        else { throw StudioError.processingFailed }
        session.videoComposition = render.videoComposition
        session.shouldOptimizeForNetworkUse = true

        // Written next to the destination, then moved there in one step, so the library never sees half a file.
        let scratch = try FileManager.default.url(
            for: .itemReplacementDirectory,
            in: .userDomainMask,
            appropriateFor: destination.deletingLastPathComponent(),
            create: true
        )
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appending(path: "\(UUID().uuidString).mp4", directoryHint: .notDirectory)
        try await session.export(to: file, as: .mp4)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: file, to: destination)
    }
}
