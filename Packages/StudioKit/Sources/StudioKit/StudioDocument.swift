import Foundation
import Observation

/// Clips that were cut or copied in a studio window, ready to paste in any of them.
@MainActor
@Observable
public final class StudioClipboard {
    public private(set) var clips: [StudioClip] = []

    public init() {}

    public var isEmpty: Bool { clips.isEmpty }

    public func put(_ clips: [StudioClip]) { self.clips = clips }
}

/// An edit in progress: the timeline, what is selected, where the playhead is, and undo. Knows nothing about windows or
/// AVFoundation.
@MainActor
@Observable
public final class StudioDocument {
    public private(set) var timeline: StudioTimeline
    public private(set) var selection: Set<UUID> = []
    /// Where the next split or paste happens, in seconds from the start.
    public private(set) var playhead: TimeInterval = 0
    /// Changes with every edit, so the preview knows when to build again.
    public private(set) var revision = 0

    public let clipboard: StudioClipboard

    private struct State: Equatable {
        var timeline: StudioTimeline
        var selection: Set<UUID>
        var playhead: TimeInterval
    }

    private var undoStack: [State] = []
    private var redoStack: [State] = []
    /// The timeline that was last saved as a movie, or the one the studio opened with.
    private var savedTimeline: StudioTimeline

    public static let undoLimit = 200

    public init(timeline: StudioTimeline, clipboard: StudioClipboard) {
        self.timeline = timeline
        self.clipboard = clipboard
        savedTimeline = timeline
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// Whether closing now would lose edits.
    public var hasUnsavedChanges: Bool { timeline != savedTimeline }

    public var selectedClips: [StudioClip] { timeline.clips.filter { selection.contains($0.id) } }
    public var canPaste: Bool { !clipboard.isEmpty }
    /// Splitting is possible where the playhead is inside a clip, away from its edges.
    public var canSplit: Bool {
        guard let (index, offset) = timeline.position(at: playhead) else { return false }
        return timeline.clips[index].split(at: offset) != nil
    }

    /// Call when the edit has been saved as a movie.
    public func markSaved() { savedTimeline = timeline }

    // MARK: - Playhead and selection

    public func movePlayhead(to time: TimeInterval) {
        playhead = min(max(0, time), timeline.duration)
    }

    /// Selects a clip. With `extending`, adds it to the selection or takes it out again, as a click with Command does.
    public func select(_ id: UUID, extending: Bool = false) {
        guard timeline.index(of: id) != nil else { return }
        if extending {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
    }

    public func selectAll() { selection = Set(timeline.clips.map(\.id)) }
    public func clearSelection() { selection = [] }

    // MARK: - Edits

    /// Cuts the clip under the playhead in two, and selects the second half.
    public func splitAtPlayhead() {
        guard let (index, _) = timeline.position(at: playhead) else { return }
        // The first half keeps the clip's identity; the second half comes right after it.
        var changed = timeline
        guard changed.split(at: playhead) else { return }
        apply(changed, selecting: [changed.clips[index + 1].id])
    }

    /// Removes the selected clips; the rest moves up.
    public func deleteSelection() {
        guard !selection.isEmpty else { return }
        let firstStart = selectedClips.first.flatMap { timeline.start(of: $0.id) } ?? playhead
        var changed = timeline
        changed.remove(selection)
        apply(changed, selecting: [], playhead: firstStart)
    }

    public func copySelection() {
        let clips = selectedClips
        guard !clips.isEmpty else { return }
        clipboard.put(clips)
    }

    public func cutSelection() {
        guard !selection.isEmpty else { return }
        copySelection()
        deleteSelection()
    }

    /// Puts the clipboard in at the playhead and selects it. The playhead moves to its end, so pasting again adds
    /// another copy after it.
    public func paste() {
        guard !clipboard.isEmpty else { return }
        insert(clipboard.clips.map { $0.duplicate() })
    }

    /// Puts clips in at the playhead, cutting the clip there in two if needed, and selects them.
    public func insert(_ clips: [StudioClip]) {
        guard !clips.isEmpty else { return }
        var changed = timeline
        let start = changed.insert(clips, at: playhead)
        let length = clips.reduce(0) { $0 + $1.duration }
        apply(changed, selecting: Set(clips.map(\.id)), playhead: start + length)
    }

    /// Moves the selected clips one place earlier (-1) or later (1).
    public func moveSelection(by step: Int) {
        guard !selection.isEmpty else { return }
        var changed = timeline
        changed.move(selection, by: step)
        guard changed != timeline else { return }
        let start = changed.clips.first { selection.contains($0.id) }.flatMap { changed.start(of: $0.id) } ?? playhead
        apply(changed, selecting: selection, playhead: start)
    }

    /// Shows a picture for another length of time.
    public func setDuration(of id: UUID, to seconds: TimeInterval) {
        guard let index = timeline.index(of: id) else { return }
        let clip = timeline.clips[index].showing(for: seconds)
        guard clip != timeline.clips[index] else { return }
        var changed = timeline
        changed.update(clip)
        apply(changed, selecting: selection)
    }

    /// Uses another part of a movie clip, given as times in the movie.
    public func trim(_ id: UUID, from start: TimeInterval, to end: TimeInterval) {
        guard let index = timeline.index(of: id) else { return }
        let clip = timeline.clips[index].trimmed(from: start, to: end)
        guard clip != timeline.clips[index] else { return }
        var changed = timeline
        changed.update(clip)
        apply(changed, selecting: selection)
    }

    public func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(current)
        restore(previous)
    }

    public func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current)
        restore(next)
    }

    // MARK: - Private

    private var current: State { State(timeline: timeline, selection: selection, playhead: playhead) }

    private func apply(_ changed: StudioTimeline, selecting ids: Set<UUID>, playhead time: TimeInterval? = nil) {
        guard changed != timeline else { return }
        undoStack.append(current)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        redoStack = []
        timeline = changed
        selection = ids.filter { changed.index(of: $0) != nil }
        movePlayhead(to: time ?? playhead)
        revision += 1
    }

    private func restore(_ state: State) {
        timeline = state.timeline
        selection = state.selection
        movePlayhead(to: state.playhead)
        revision += 1
    }
}
