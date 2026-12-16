import AVFoundation

/// What a recording's file is wanted for, worded for questions.
enum FilePurpose {
    case sharing, copying, exporting

    var verb: String {
        switch self {
        case .sharing: "Share"
        case .copying: "Copy"
        case .exporting: "Export"
        }
    }

    var gerund: String {
        switch self {
        case .sharing: "sharing"
        case .copying: "copying"
        case .exporting: "exporting"
        }
    }
}

/// Recordings keep microphone and system sound in separate tracks.
enum SeparateSound {
    /// How many of the movies have more than one audio track.
    @concurrent
    static func count(in movies: [URL]) async -> Int {
        var count = 0
        for movie in movies {
            let tracks = try? await AVURLAsset(url: movie).loadTracks(withMediaType: .audio)
            if let tracks, tracks.count > 1 { count += 1 }
        }
        return count
    }
}
