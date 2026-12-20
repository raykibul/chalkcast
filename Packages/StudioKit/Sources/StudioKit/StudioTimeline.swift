import Foundation

/// Clips played one after the other. A value: every edit makes a new timeline, so undo only has to keep old ones.
public struct StudioTimeline: Equatable, Sendable {
    public private(set) var clips: [StudioClip]

    public init(clips: [StudioClip] = []) {
        self.clips = clips
    }

    public var isEmpty: Bool { clips.isEmpty }

    public var duration: TimeInterval { clips.reduce(0) { $0 + $1.duration } }

    /// When each clip starts, in the order of `clips`.
    public var startTimes: [TimeInterval] {
        var times: [TimeInterval] = []
        var time: TimeInterval = 0
        for clip in clips {
            times.append(time)
            time += clip.duration
        }
        return times
    }

    public func index(of id: UUID) -> Int? { clips.firstIndex { $0.id == id } }

    /// When the clip starts. Nil if it is not on the timeline.
    public func start(of id: UUID) -> TimeInterval? {
        guard let index = index(of: id) else { return nil }
        return clips[..<index].reduce(0) { $0 + $1.duration }
    }

    /// The clip playing at `time`, and how far into it. At the very end, the last clip.
    public func position(at time: TimeInterval) -> (index: Int, offset: TimeInterval)? {
        guard !clips.isEmpty else { return nil }
        var start: TimeInterval = 0
        for (index, clip) in clips.enumerated() {
            if time < start + clip.duration { return (index, max(0, time - start)) }
            start += clip.duration
        }
        return (clips.count - 1, clips[clips.count - 1].duration)
    }

    // MARK: - Edits

    /// Cuts the clip playing at `time` in two. Returns false where nothing was cut: at a clip's edge, or when a part
    /// would be too short.
    @discardableResult
    public mutating func split(at time: TimeInterval) -> Bool {
        guard let (index, offset) = position(at: time), let (first, second) = clips[index].split(at: offset) else {
            return false
        }
        clips.replaceSubrange(index...index, with: [first, second])
        return true
    }

    /// Puts clips in at `time`, cutting the clip there in two if needed, and moves the rest later. Returns where they
    /// start.
    @discardableResult
    public mutating func insert(_ new: [StudioClip], at time: TimeInterval) -> TimeInterval {
        let index = boundary(near: time)
        clips.insert(contentsOf: new, at: index)
        return clips[..<index].reduce(0) { $0 + $1.duration }
    }

    /// Takes clips out; the rest moves up to close the gap.
    public mutating func remove(_ ids: Set<UUID>) {
        clips.removeAll { ids.contains($0.id) }
    }

    /// Moves a clip `steps` places later (or earlier when negative), staying on the timeline.
    public mutating func move(_ id: UUID, by steps: Int) {
        guard let index = index(of: id) else { return }
        let target = min(max(0, index + steps), clips.count - 1)
        guard target != index else { return }
        let clip = clips.remove(at: index)
        clips.insert(clip, at: target)
    }

    /// Moves several clips together, keeping their order. Nothing moves if one of them is already at the edge.
    public mutating func move(_ ids: Set<UUID>, by step: Int) {
        let indices = clips.indices.filter { ids.contains(clips[$0].id) }
        guard step != 0, let first = indices.first, let last = indices.last else { return }
        guard first + step >= 0, last + step < clips.count else { return }
        let ordered = step > 0 ? Array(indices.reversed()) : indices
        for index in ordered {
            let clip = clips.remove(at: index)
            clips.insert(clip, at: index + step)
        }
    }

    /// Replaces a clip by a changed version of it, such as a picture shown for longer.
    public mutating func update(_ clip: StudioClip) {
        guard let index = index(of: clip.id) else { return }
        clips[index] = clip
    }

    /// The index at which clips go in at `time`: the edge nearest to it after splitting the clip there.
    private mutating func boundary(near time: TimeInterval) -> Int {
        guard time > 0 else { return 0 }
        guard time < duration else { return clips.count }
        split(at: time)
        // After a split `time` is an edge, unless a part would have been too short: then the nearer edge.
        var start: TimeInterval = 0
        for (index, clip) in clips.enumerated() {
            let end = start + clip.duration
            if time < end { return time - start <= end - time ? index : index + 1 }
            start = end
        }
        return clips.count
    }
}
