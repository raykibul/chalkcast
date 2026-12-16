import Foundation
import SwiftData

/// One recording in the library. Change it through `LibraryStore`, which keeps the file in step.
@Model
public final class RecordingItem {
    @Attribute(.unique) public private(set) var id: UUID
    /// Always what the file name says.
    public internal(set) var title: String
    /// When the recording was made.
    public internal(set) var date: Date
    /// Length in seconds.
    public internal(set) var duration: TimeInterval
    public internal(set) var pixelWidth: Int
    public internal(set) var pixelHeight: Int
    public internal(set) var fileSize: Int64
    /// The file was not found at the last rescan. The record stays and recovers if the file comes back.
    public internal(set) var isMissing: Bool
    public internal(set) var filePath: String
    /// Last known thumbnail. The cache may have been emptied since; `LibraryStore.thumbnail(for:)` always works.
    public internal(set) var thumbnailPath: String?
    /// Reserved for transcripts (spec 6.9).
    public var transcriptPath: String?

    var fileIdentity: String
    var fingerprint: String
    var fileModified: Date

    public var url: URL { URL(filePath: filePath, directoryHint: .notDirectory) }

    init(title: String, date: Date, file: FileFacts, fingerprint: String, info: MovieInfo) {
        id = UUID()
        self.title = title
        self.date = date
        duration = info.duration.seconds
        pixelWidth = Int(info.displaySize.width.rounded())
        pixelHeight = Int(info.displaySize.height.rounded())
        fileSize = file.size
        isMissing = false
        filePath = file.path
        fileIdentity = file.identity
        self.fingerprint = fingerprint
        fileModified = file.modified
    }
}
