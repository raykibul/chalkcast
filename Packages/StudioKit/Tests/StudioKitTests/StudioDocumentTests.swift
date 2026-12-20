import Foundation
import Testing

@testable import StudioKit

@MainActor
struct StudioDocumentTests {
    private func document(_ clips: [StudioClip], clipboard: StudioClipboard = StudioClipboard()) -> StudioDocument {
        StudioDocument(timeline: StudioTimeline(clips: clips), clipboard: clipboard)
    }

    @Test func splitAtThePlayheadSelectsTheSecondHalf() throws {
        let edit = document([movie("a", 10)])
        edit.movePlayhead(to: 3)
        #expect(edit.canSplit)
        edit.splitAtPlayhead()
        #expect(edit.timeline.durations == [3, 7])
        #expect(edit.selection == [edit.timeline.clips[1].id])
        #expect(edit.hasUnsavedChanges)
    }

    @Test func cutAndPasteMovesAPartElsewhere() {
        let edit = document([movie("a", 10), movie("b", 5)])
        edit.select(edit.timeline.clips[0].id)
        edit.cutSelection()
        #expect(edit.timeline.titles == ["b"])
        #expect(edit.playhead == 0)
        edit.movePlayhead(to: 5)
        edit.paste()
        #expect(edit.timeline.titles == ["b", "a"])
        #expect(edit.playhead == 15)
        #expect(edit.selection == [edit.timeline.clips[1].id])
    }

    @Test func pastingTwiceMakesTwoClips() {
        let edit = document([movie("a", 2)])
        edit.selectAll()
        edit.copySelection()
        edit.movePlayhead(to: 2)
        edit.paste()
        edit.paste()
        #expect(edit.timeline.titles == ["a", "a", "a"])
        #expect(Set(edit.timeline.clips.map(\.id)).count == 3)
    }

    @Test func theClipboardIsSharedBetweenStudios() {
        let clipboard = StudioClipboard()
        let first = document([movie("a", 2)], clipboard: clipboard)
        let second = document([movie("b", 2)], clipboard: clipboard)
        first.selectAll()
        first.copySelection()
        #expect(second.canPaste)
        second.paste()
        #expect(second.timeline.titles == ["a", "b"])
    }

    @Test func deleteClosesTheGapAndMovesThePlayheadThere() {
        let edit = document([movie("a", 4), movie("b", 4), movie("c", 4)])
        edit.select(edit.timeline.clips[1].id)
        edit.movePlayhead(to: 11)
        edit.deleteSelection()
        #expect(edit.timeline.titles == ["a", "c"])
        #expect(edit.playhead == 4)
        #expect(edit.selection.isEmpty)
    }

    @Test func insertGoesInAtThePlayhead() {
        let edit = document([movie("a", 10)])
        edit.movePlayhead(to: 6)
        edit.insert([picture("p", 2)])
        #expect(edit.timeline.titles == ["a", "p", "a"])
        #expect(edit.playhead == 8)
    }

    @Test func undoAndRedoGoBackAndForth() {
        let edit = document([movie("a", 10)])
        let original = edit.timeline
        edit.movePlayhead(to: 5)
        edit.splitAtPlayhead()
        let split = edit.timeline
        #expect(edit.canUndo)
        edit.undo()
        #expect(edit.timeline == original)
        #expect(!edit.hasUnsavedChanges)
        #expect(edit.canRedo)
        edit.redo()
        #expect(edit.timeline == split)
        // A new edit forgets what could be redone.
        edit.undo()
        edit.selectAll()
        edit.deleteSelection()
        #expect(!edit.canRedo)
    }

    @Test func savingMarksTheEditAsSaved() {
        let edit = document([movie("a", 10)])
        edit.movePlayhead(to: 5)
        edit.splitAtPlayhead()
        edit.markSaved()
        #expect(!edit.hasUnsavedChanges)
    }

    @Test func movingTheSelection() {
        let edit = document([movie("a", 1), movie("b", 2), movie("c", 3)])
        edit.select(edit.timeline.clips[0].id)
        edit.moveSelection(by: 1)
        #expect(edit.timeline.titles == ["b", "a", "c"])
        #expect(edit.playhead == 2)
        let revision = edit.revision
        edit.moveSelection(by: -5)
        #expect(edit.timeline.titles == ["b", "a", "c"])
        #expect(edit.revision == revision)
    }

    @Test func commandClickAddsAndRemoves() {
        let edit = document([movie("a", 1), movie("b", 1)])
        let (a, b) = (edit.timeline.clips[0].id, edit.timeline.clips[1].id)
        edit.select(a)
        edit.select(b, extending: true)
        #expect(edit.selection == [a, b])
        edit.select(a, extending: true)
        #expect(edit.selection == [b])
        edit.select(a)
        #expect(edit.selection == [a])
    }

    @Test func playheadStaysOnTheTimeline() {
        let edit = document([movie("a", 10)])
        edit.movePlayhead(to: 40)
        #expect(edit.playhead == 10)
        edit.movePlayhead(to: -1)
        #expect(edit.playhead == 0)
    }

    @Test func pictureDurationIsUndoable() {
        let edit = document([picture("p", 5)])
        let id = edit.timeline.clips[0].id
        edit.setDuration(of: id, to: 8)
        #expect(edit.timeline.duration == 8)
        edit.undo()
        #expect(edit.timeline.duration == 5)
    }
}
