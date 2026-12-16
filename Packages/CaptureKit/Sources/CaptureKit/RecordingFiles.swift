import AVFoundation

/// Names, places and moves recording files. Nothing here ever replaces an existing file.
enum RecordingFiles {
    static let inProgressFolderName = ".inprogress"
    private static let remuxSuffix = ".remux.mp4"
    private static let conversionTagLength = 8

    static func inProgressFolder(in library: URL) -> URL {
        library.appending(path: inProgressFolderName, directoryHint: .isDirectory)
    }

    static func prepareFolders(in library: URL) throws {
        let folder = inProgressFolder(in: library)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw RecordingError.folderNotWritable
        }
        guard FileManager.default.isWritableFile(atPath: folder.path), access(library.path, W_OK) == 0 else {
            throw RecordingError.folderNotWritable
        }
    }

    /// "YYYY-MM-DD HH.mm – title", safe for APFS, exFAT and file servers.
    static func baseName(title: String, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(
            format: "%04d-%02d-%02d %02d.%02d",
            parts.year ?? 0,
            parts.month ?? 0,
            parts.day ?? 0,
            parts.hour ?? 0,
            parts.minute ?? 0
        )
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var clean = title.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespaces)
        // File names may have 255 bytes; leave room for the date, a number and the extension.
        while clean.utf8.count > 180 { clean.removeLast() }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return "\(stamp) – \(clean.isEmpty ? "Lesson" : clean)"
    }

    /// A new in-progress `.mov` that belongs to the caller until the claim is released.
    static func reserveInProgress(in library: URL, baseName: String) -> (movie: URL, claim: InProgressClaim) {
        let folder = inProgressFolder(in: library)
        for name in names(baseName) {
            let movie = folder.appending(path: name + ".mov")
            guard let claim = InProgressClaim.claim(movie) else { continue }
            if !FileManager.default.fileExists(atPath: movie.path) { return (movie, claim) }
            claim.release()
        }
        fatalError("names is endless")
    }

    static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int64) ?? 0
    }

    /// How long finishing a movie of this size may take: 30 s plus time to copy it at 10 MB/s, slower than any disk that
    /// can be recorded to. About four minutes for an hour in standard quality. Mixing two sound tracks depends on their
    /// length instead, which says little about the size of the file: a lesson on a whiteboard is small. It took up to
    /// half a minute per hour on a busy Mac; four times that is allowed.
    static func finishingLimit(bytes: Int64, secondsToMix: TimeInterval) -> Duration {
        .seconds(30 + Double(bytes) / 10_000_000 + secondsToMix / 30)
    }

    /// Moves `file` into `folder` as "baseName.ext", or "baseName 2.ext" and so on when taken.
    static func move(_ file: URL, into folder: URL, baseName: String) throws -> URL {
        for name in names(baseName) {
            let destination = folder.appending(path: "\(name).\(file.pathExtension)")
            if renamex_np(file.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
            switch errno {
            case EEXIST: continue
            case ENOTSUP, EINVAL:
                // Some external and network volumes have no exclusive rename.
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                try FileManager.default.moveItem(at: file, to: destination)
                return destination
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        fatalError("names is endless")
    }

    private static func names(_ baseName: String) -> some Sequence<String> {
        (1...).lazy.map { $0 == 1 ? baseName : "\(baseName) \($0)" }
    }

    /// Turns an in-progress `.mov` into a file in the library and removes it. Falls back to moving the `.mov` itself
    /// when the conversion fails or is not done by `deadline`; if even that fails the `.mov` stays where it is. The
    /// caller holds the claim on the movie.
    static func publish(
        _ movie: URL,
        into library: URL,
        by deadline: ContinuousClock.Instant,
        remux: @escaping Remuxer
    ) async throws -> URL {
        let baseName = movie.deletingPathExtension().lastPathComponent
        removeConversionLeftovers(of: movie)
        // A name of its own, because a conversion that was given up may still be running.
        let converted = movie.deletingLastPathComponent()
            .appending(path: "\(baseName).\(UUID().uuidString.prefix(conversionTagLength))\(remuxSuffix)")
        let conversion = Task { try await remux(movie, converted) }
        switch await outcome(of: conversion, by: deadline) {
        case .success:
            if let result = try? move(converted, into: library, baseName: baseName) {
                try? FileManager.default.removeItem(at: movie)
                return result
            }
            log.error("Could not move the converted file, keeping the mov")
        case .failure(let error):
            log.error("Remux failed, keeping the mov: \(error.localizedDescription, privacy: .private)")
        case nil:
            log.error("Remux took too long, keeping the mov")
            conversion.cancel()
            Task {
                _ = await conversion.result
                try? FileManager.default.removeItem(at: converted)
            }
        }
        try? FileManager.default.removeItem(at: converted)
        return try move(movie, into: library, baseName: baseName)
    }

    /// Deletes what interrupted conversions of this very movie left behind. The caller holds the claim on the movie.
    static func removeConversionLeftovers(of movie: URL) {
        let baseName = movie.deletingPathExtension().lastPathComponent
        for leftover in conversions(in: movie.deletingLastPathComponent()) where leftover.baseName == baseName {
            try? FileManager.default.removeItem(at: leftover.file)
        }
    }

    /// Deletes every unfinished conversion whose movie nobody is working on. They are never the only copy: the movie is
    /// deleted only after its conversion was moved to the library. Movies are not touched. Returns how many were deleted.
    static func removeAbandonedConversions(in library: URL) -> Int {
        let folder = inProgressFolder(in: library)
        var count = 0
        for leftover in conversions(in: folder) {
            guard let claim = InProgressClaim.claim(folder.appending(path: leftover.baseName + ".mov")) else {
                continue
            }
            defer { claim.release() }
            if (try? FileManager.default.removeItem(at: leftover.file)) != nil { count += 1 }
        }
        return count
    }

    /// Files named as `publish` names its conversions, with the name of the movie they were made from.
    private static func conversions(in folder: URL) -> [(file: URL, baseName: String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(remuxSuffix) else { return nil }
            let parts = name.dropLast(remuxSuffix.count)
            let tag = parts.suffix(conversionTagLength)
            let baseName = parts.dropLast(conversionTagLength + 1)
            guard !baseName.isEmpty, tag.allSatisfy(\.isHexDigit), parts.dropLast(conversionTagLength).last == "."
            else {
                return nil
            }
            return (folder.appending(path: name), String(baseName))
        }
    }
}

typealias Remuxer = @Sendable (_ movie: URL, _ output: URL) async throws -> Void

/// What a finished recording goes through: an `.mp4` that other apps play with all of its sound.
@Sendable func convertForSharing(_ movie: URL, to output: URL) async throws {
    if try await AVURLAsset(url: movie).loadTracks(withMediaType: .audio).count > 1 {
        do {
            try await SoundMixer.mix(movie, to: output)
            try await verify(output, against: movie, audioTracks: 1)
            return
        } catch {
            try Task.checkCancellation()
            log.error("Mixing failed, keeping the tracks apart: \(error.localizedDescription, privacy: .private)")
            try? FileManager.default.removeItem(at: output)
        }
    }
    try await passthroughRemux(movie, to: output)
}

/// Rewraps a movie as `.mp4` without encoding it again, and checks that nothing got lost on the way.
@Sendable func passthroughRemux(_ movie: URL, to output: URL) async throws {
    let asset = AVURLAsset(url: movie)
    guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
        throw CocoaError(.fileWriteUnknown)
    }
    // `shouldOptimizeForNetworkUse` stays off: it writes everything twice, which takes several times as long.
    try await export.export(to: output, as: .mp4)

    try await verify(output, against: movie)
}

/// Throws unless `output` is as long as `movie` and has its tracks, or the given number of audio tracks.
private func verify(_ output: URL, against movie: URL, audioTracks: Int? = nil) async throws {
    let (before, after) = try await (
        AVURLAsset(url: movie).load(.duration, .tracks), AVURLAsset(url: output).load(.duration, .tracks)
    )
    func count(_ tracks: [AVAssetTrack], _ type: AVMediaType) -> Int { tracks.filter { $0.mediaType == type }.count }
    guard count(before.1, .video) == count(after.1, .video),
        count(after.1, .audio) == audioTracks ?? count(before.1, .audio),
        abs(before.0.seconds - after.0.seconds) < 0.5
    else { throw CocoaError(.fileWriteUnknown) }
}
