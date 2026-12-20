import AVFoundation

/// What a recording's file is wanted for, worded for questions.
enum FilePurpose {
    case sharing, copying, exporting, dragging, editing

    var verb: String {
        switch self {
        case .sharing: "Share"
        case .copying: "Copy"
        case .exporting: "Export"
        case .dragging: "Drag"
        case .editing: "Edit"
        }
    }

    var gerund: String {
        switch self {
        case .sharing: "sharing"
        case .copying: "copying"
        case .exporting: "exporting"
        case .dragging: "dragging"
        case .editing: "editing"
        }
    }

    /// What is left to do after an answer. A drag can't wait for one.
    var nextStep: String? { self == .dragging ? "Then drag it again." : nil }
}

/// Files in which microphone and system sound are separate tracks: recordings of older versions, and those whose sounds
/// could not be mixed.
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
