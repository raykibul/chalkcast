import Foundation

/// One piece of an edit: a part of a movie, or a picture shown for a while.
public struct StudioClip: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case movie, image
    }

    /// Shorter pieces are left out of a split: nobody can see or select them.
    public static let minimumDuration: TimeInterval = 0.1
    /// How long a picture stays on screen when it is added.
    public static let defaultImageDuration: TimeInterval = 5
    /// The longest a picture can stay.
    public static let maximumImageDuration: TimeInterval = 600

    public let id: UUID
    public let kind: Kind
    public let url: URL
    /// What the timeline shows on the clip.
    public var title: String
    /// Where the part used starts in the movie. Always zero for a picture.
    public private(set) var sourceStart: TimeInterval
    /// How long the clip plays.
    public private(set) var duration: TimeInterval
    /// Length of the whole movie. Nil for a picture, which can last as long as wanted.
    public let sourceDuration: TimeInterval?

    /// The whole of a movie.
    public static func movie(url: URL, title: String, duration: TimeInterval) -> StudioClip {
        StudioClip(
            id: UUID(),
            kind: .movie,
            url: url,
            title: title,
            sourceStart: 0,
            duration: max(duration, minimumDuration),
            sourceDuration: max(duration, minimumDuration)
        )
    }

    /// A picture, shown for `duration` seconds.
    public static func image(url: URL, title: String, duration: TimeInterval = defaultImageDuration) -> StudioClip {
        StudioClip(
            id: UUID(),
            kind: .image,
            url: url,
            title: title,
            sourceStart: 0,
            duration: min(max(duration, minimumDuration), maximumImageDuration),
            sourceDuration: nil
        )
    }

    /// Where the part used ends in the movie.
    public var sourceEnd: TimeInterval { sourceStart + duration }

    /// The same content as a new clip, for pasting it a second time.
    public func duplicate() -> StudioClip {
        StudioClip(
            id: UUID(),
            kind: kind,
            url: url,
            title: title,
            sourceStart: sourceStart,
            duration: duration,
            sourceDuration: sourceDuration
        )
    }

    /// The two halves around `offset`, seconds from the start of the clip. Nil if either half would be too short to
    /// keep.
    public func split(at offset: TimeInterval) -> (StudioClip, StudioClip)? {
        guard offset >= Self.minimumDuration, duration - offset >= Self.minimumDuration else { return nil }
        var first = self
        first.duration = offset
        var second = duplicate()
        second.sourceStart = sourceStart + offset
        second.duration = duration - offset
        return (first, second)
    }

    /// A picture shown for another length of time. A movie stays as it is: its length comes from the part used.
    public func showing(for seconds: TimeInterval) -> StudioClip {
        guard kind == .image else { return self }
        var changed = self
        changed.duration = min(max(seconds, Self.minimumDuration), Self.maximumImageDuration)
        return changed
    }

    /// The part of the movie used, moved to start and end at the given source times. Kept inside the movie, and at
    /// least `minimumDuration` long. A picture stays as it is.
    public func trimmed(from start: TimeInterval, to end: TimeInterval) -> StudioClip {
        guard kind == .movie, let sourceDuration else { return self }
        let lower = min(max(0, start), sourceDuration - Self.minimumDuration)
        let upper = min(max(end, lower + Self.minimumDuration), sourceDuration)
        var changed = self
        changed.sourceStart = lower
        changed.duration = upper - lower
        return changed
    }
}
