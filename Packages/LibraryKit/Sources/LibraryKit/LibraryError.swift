import Foundation

/// Failures a teacher may need to hear about; `localizedDescription` is ready to show.
public enum LibraryError: Error, Equatable {
    /// The file is no longer where the library last saw it. A rescan may find it again.
    case fileMissing
    /// The file can't be read as a movie with a picture.
    case notAMovie
    /// The file lives in the hidden folder for recordings that are still being written.
    case stillRecording
    /// The file was changed, renamed or removed by something else while it was being worked on.
    case fileChanged
    /// The part to keep is empty or lies outside the recording.
    case emptyRange
    /// The video can't be copied as it is; only a re-encoding operation will work for it.
    case needsReencoding
    /// The new file did not pass its check, so it was discarded and the original left alone.
    case verificationFailed
    /// An export may not overwrite the recording it reads.
    case destinationIsSource
    /// AVFoundation stopped without saying why.
    case processingFailed
}

extension LibraryError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .fileMissing: "The recording's file can't be found. It may have been moved or deleted."
        case .notAMovie: "This file isn't a video that can be opened."
        case .stillRecording: "This recording isn't finished yet."
        case .fileChanged: "The recording was changed while it was being edited. Please try again."
        case .emptyRange: "There is nothing left to keep. Choose a longer part of the recording."
        case .needsReencoding: "This video has to be converted first. Choose a different quality."
        case .verificationFailed: "The new video wasn't saved correctly, so your original was left as it is."
        case .destinationIsSource: "Choose a different name or folder, so the original isn't overwritten."
        case .processingFailed: "The video couldn't be processed."
        }
    }
}
