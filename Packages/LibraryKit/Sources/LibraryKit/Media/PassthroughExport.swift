import AVFoundation

/// Copies a time range of a movie into a new file without re-encoding, keeping every track.
enum PassthroughExport {
    static func run(
        _ asset: AVURLAsset,
        range: CMTimeRange,
        to url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let type = AVFileType(forExtensionOf: url)
        guard
            await AVAssetExportSession.compatibility(
                ofExportPreset: AVAssetExportPresetPassthrough,
                with: asset,
                outputFileType: type
            ), let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
        else { throw LibraryError.needsReencoding }
        session.timeRange = range
        session.shouldOptimizeForNetworkUse = true

        let states = session.states(updateInterval: 0.1)
        let monitor = Task {
            for await state in states {
                if case .exporting(let current) = state { progress(current.fractionCompleted) }
            }
        }
        do {
            try await session.export(to: url, as: type)
        } catch {
            monitor.cancel()
            try Task.checkCancellation()
            throw error
        }
        // Waiting keeps a late update from arriving after the caller has reported the end.
        monitor.cancel()
        await monitor.value
        try Task.checkCancellation()
    }
}
