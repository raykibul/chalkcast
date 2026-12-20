import Foundation

/// Failures a teacher may need to hear about; `localizedDescription` is ready to show.
public enum StudioError: Error, Equatable {
    /// There are no clips to play or save.
    case emptyTimeline
    /// A movie on the timeline can't be read. Carries the clip's title.
    case unreadableMovie(String)
    /// A picture on the timeline can't be read. Carries the clip's title.
    case unreadableImage(String)
    /// AVFoundation stopped without saying why.
    case processingFailed
}

extension StudioError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyTimeline: "There is nothing on the timeline yet. Add a clip or a picture first."
        case .unreadableMovie(let title):
            "“\(title)” can't be read as a video. It may have been moved or deleted."
        case .unreadableImage(let title):
            "“\(title)” can't be read as a picture. It may have been moved or deleted."
        case .processingFailed: "The video couldn't be put together."
        }
    }
}
