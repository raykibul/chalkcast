import Foundation
import Testing

@testable import StudioKit

/// Clips of whole seconds, named so failures are easy to read.
func movie(_ title: String, _ seconds: TimeInterval) -> StudioClip {
    .movie(url: URL(filePath: "/tmp/\(title).mp4"), title: title, duration: seconds)
}

func picture(_ title: String, _ seconds: TimeInterval = StudioClip.defaultImageDuration) -> StudioClip {
    .image(url: URL(filePath: "/tmp/\(title).png"), title: title, duration: seconds)
}

extension StudioTimeline {
    var titles: [String] { clips.map(\.title) }
    var durations: [TimeInterval] { clips.map(\.duration) }
}

struct StudioTimelineTests {
    @Test func durationAndStartTimesAddUp() {
        let timeline = StudioTimeline(clips: [movie("a", 10), picture("b", 5), movie("c", 2.5)])
        #expect(timeline.duration == 17.5)
        #expect(timeline.startTimes == [0, 10, 15])
        #expect(timeline.start(of: timeline.clips[2].id) == 15)
    }

    @Test func positionFindsTheClipPlayingAtATime() throws {
        let timeline = StudioTimeline(clips: [movie("a", 10), movie("b", 5)])
        func place(_ time: TimeInterval) throws -> [Double] {
            let found = try #require(timeline.position(at: time))
            return [Double(found.index), found.offset]
        }
        #expect(try place(0) == [0, 0])
        #expect(try place(12) == [1, 2])
        // An edge belongs to the clip that starts there.
        #expect(try place(10) == [1, 0])
        // The very end is the end of the last clip.
        #expect(try place(15) == [1, 5])
        #expect(StudioTimeline().position(at: 0)?.index == nil)
    }

    @Test func splitCutsTheClipAndKeepsTheSourceTimes() {
        var timeline = StudioTimeline(clips: [movie("a", 10)])
        #expect(timeline.split(at: 4))
        #expect(timeline.durations == [4, 6])
        #expect(timeline.clips[0].sourceStart == 0)
        #expect(timeline.clips[1].sourceStart == 4)
        #expect(timeline.clips[0].id != timeline.clips[1].id)
        #expect(timeline.duration == 10)
    }

    @Test func splitAtAnEdgeOrTooCloseToOneDoesNothing() {
        var timeline = StudioTimeline(clips: [movie("a", 10), movie("b", 5)])
        #expect(!timeline.split(at: 0))
        #expect(!timeline.split(at: 10))
        #expect(!timeline.split(at: 10.05))
        #expect(!timeline.split(at: 15))
        #expect(timeline.titles == ["a", "b"])
    }

    @Test func insertInTheMiddleOfAClipSplitsIt() {
        var timeline = StudioTimeline(clips: [movie("a", 10)])
        let start = timeline.insert([picture("p", 3)], at: 4)
        #expect(start == 4)
        #expect(timeline.titles == ["a", "p", "a"])
        #expect(timeline.durations == [4, 3, 6])
        #expect(timeline.clips[2].sourceStart == 4)
    }

    @Test func insertAtTheEdgesAddsBeforeOrAfter() {
        var timeline = StudioTimeline(clips: [movie("a", 10)])
        #expect(timeline.insert([movie("first", 1)], at: 0) == 0)
        #expect(timeline.insert([movie("last", 1)], at: 99) == 11)
        #expect(timeline.titles == ["first", "a", "last"])
    }

    @Test func insertTooCloseToAnEdgeGoesToThatEdge() {
        var timeline = StudioTimeline(clips: [movie("a", 10), movie("b", 10)])
        timeline.insert([picture("p", 1)], at: 9.95)
        #expect(timeline.titles == ["a", "p", "b"])
        timeline.insert([picture("q", 1)], at: 11.02)
        #expect(timeline.titles == ["a", "p", "q", "b"])
    }

    @Test func removeClosesTheGap() {
        let clips = [movie("a", 1), movie("b", 2), movie("c", 3)]
        var timeline = StudioTimeline(clips: clips)
        timeline.remove([clips[1].id])
        #expect(timeline.titles == ["a", "c"])
        #expect(timeline.startTimes == [0, 1])
    }

    @Test func moveStaysOnTheTimeline() {
        let clips = [movie("a", 1), movie("b", 1), movie("c", 1)]
        var timeline = StudioTimeline(clips: clips)
        timeline.move(clips[0].id, by: 1)
        #expect(timeline.titles == ["b", "a", "c"])
        timeline.move(clips[0].id, by: 5)
        #expect(timeline.titles == ["b", "c", "a"])
        timeline.move(clips[0].id, by: -9)
        #expect(timeline.titles == ["a", "b", "c"])
    }

    @Test func movingSeveralKeepsTheirOrder() {
        let clips = [movie("a", 1), movie("b", 1), movie("c", 1), movie("d", 1)]
        var timeline = StudioTimeline(clips: clips)
        timeline.move([clips[1].id, clips[2].id], by: 1)
        #expect(timeline.titles == ["a", "d", "b", "c"])
        // Already at the end: nothing moves.
        timeline.move([clips[1].id, clips[2].id], by: 1)
        #expect(timeline.titles == ["a", "d", "b", "c"])
        timeline.move([clips[1].id, clips[2].id], by: -1)
        #expect(timeline.titles == ["a", "b", "c", "d"])
    }

    @Test func picturesCanLastLongerButMoviesKeepTheirLength() {
        let still = picture("p", 5).showing(for: 12)
        #expect(still.duration == 12)
        #expect(picture("p").showing(for: 0).duration == StudioClip.minimumDuration)
        #expect(picture("p").showing(for: 9_999).duration == StudioClip.maximumImageDuration)
        #expect(movie("a", 10).showing(for: 3).duration == 10)
    }

    @Test func trimStaysInsideTheMovie() {
        let clip = movie("a", 10)
        let middle = clip.trimmed(from: 2, to: 7)
        #expect(middle.sourceStart == 2)
        #expect(middle.duration == 5)
        let beyond = clip.trimmed(from: -3, to: 40)
        #expect(beyond.sourceStart == 0)
        #expect(beyond.duration == 10)
        let backwards = clip.trimmed(from: 6, to: 1)
        #expect(backwards.duration == StudioClip.minimumDuration)
        let still = picture("p")
        #expect(still.trimmed(from: 1, to: 2) == still)
    }
}
