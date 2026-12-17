import CoreGraphics
import Synchronization
import Testing

@testable import CaptureKit

@Suite struct WindowLayoutTests {
    private let main = WindowLayout.Display(id: 1, frame: CGRect(x: 0, y: 0, width: 1500, height: 1000))
    private let left = WindowLayout.Display(id: 2, frame: CGRect(x: -2000, y: -100, width: 2000, height: 1200))

    private func layout(_ window: CGRect, video: CGSize = CGSize(width: 800, height: 600)) -> WindowLayout? {
        WindowLayout(window: window, displays: [main, left], videoSize: video)
    }

    @Test func aWindowFillsTheVideoMadeForIt() {
        let result = layout(CGRect(x: 100, y: 50, width: 400, height: 300))
        #expect(result?.displayID == 1)
        #expect(result?.sourceRect == CGRect(x: 100, y: 50, width: 400, height: 300))
        #expect(result?.destinationRect == CGRect(x: 0, y: 0, width: 800, height: 600))
    }

    @Test func aResizedWindowIsFittedInside() {
        let result = layout(CGRect(x: 0, y: 0, width: 800, height: 300))
        #expect(result?.destinationRect == CGRect(x: 0, y: 150, width: 800, height: 300))
        let tall = layout(CGRect(x: 0, y: 0, width: 300, height: 900))
        #expect(tall?.destinationRect == CGRect(x: 300, y: 0, width: 200, height: 600))
    }

    @Test func theDisplayThatShowsMostOfItIsUsed() {
        let result = layout(CGRect(x: -300, y: 0, width: 400, height: 300))
        #expect(result?.displayID == 2)
        // The quarter on the other display stays black.
        #expect(result?.sourceRect == CGRect(x: 1700, y: 100, width: 300, height: 300))
        #expect(result?.destinationRect == CGRect(x: 0, y: 0, width: 600, height: 600))
    }

    @Test func partsOffTheScreenKeepTheirPlace() {
        let result = layout(CGRect(x: 1300, y: -0, width: 400, height: 300))
        #expect(result?.sourceRect == CGRect(x: 1300, y: 0, width: 200, height: 300))
        #expect(result?.destinationRect == CGRect(x: 0, y: 0, width: 400, height: 600))
    }

    @Test func aWindowOnNoDisplayHasNoLayout() {
        #expect(layout(CGRect(x: 5000, y: 0, width: 400, height: 300)) == nil)
        #expect(layout(.zero) == nil)
    }
}

@Suite struct WindowWatchTests {
    private final class Window: Sendable {
        let place = Mutex<WindowPlace?>(WindowPlace(frame: CGRect(x: 0, y: 0, width: 10, height: 10), isVisible: true))
        let changes = Mutex<[WindowWatch.Change]>([])
        let now = Mutex(0.0)
        func set(_ place: WindowPlace?) { self.place.withLock { $0 = place } }
        var seen: [WindowWatch.Change] { changes.withLock { $0 } }
    }

    private func watch(_ window: Window) -> WindowWatch {
        WindowWatch(id: 1, place: window.place.withLock { $0! }) { _ in
            window.place.withLock { $0 }
        } now: {
            window.now.withLock { $0 }
        } report: { change in
            window.changes.withLock { $0.append(change) }
        }
    }

    @Test func picturesAreHeldBackWhileTheWindowIsHidden() {
        let window = Window()
        let watch = watch(window)
        #expect(watch.look() == .shows)
        let hidden = WindowPlace(frame: CGRect(x: 0, y: 0, width: 10, height: 10), isVisible: false)
        window.set(hidden)
        #expect(watch.look() == .doesNotShow && watch.look() == .doesNotShow)
        #expect(window.seen == [.moved(hidden)])
        let moved = WindowPlace(frame: CGRect(x: 5, y: 0, width: 10, height: 10), isVisible: true)
        window.set(moved)
        #expect(watch.look(atPictureFrom: 0) == .mayShow)
        #expect(window.seen == [.moved(hidden), .moved(moved)])
        window.now.withLock { $0 = 1 }
        #expect(watch.look(atPictureFrom: 0.05) == .mayShow, "taken before it was back")
        #expect(watch.look(atPictureFrom: 0.2) == .shows)
        watch.setTurning(true)
        #expect(watch.look() == .doesNotShow)
        watch.setTurning(false)
        #expect(watch.look() == .mayShow)
        window.now.withLock { $0 = 2 }
        #expect(watch.look() == .shows)
    }

    @Test func picturesWaitForTheStreamWhenTheWindowJumps() {
        let window = Window()
        let watch = watch(window)
        window.set(WindowPlace(frame: CGRect(x: 4, y: 0, width: 10, height: 10), isVisible: true))
        #expect(watch.look() == .shows, "a window that is dragged stays in the video")
        let far = CGRect(x: 100, y: 0, width: 10, height: 10)
        window.set(WindowPlace(frame: far, isVisible: true))
        #expect(watch.look() == .doesNotShow)
        watch.setShownFrame(far)
        window.now.withLock { $0 = 1 }
        #expect(watch.look(atPictureFrom: 0.5) == .mayShow)
        #expect(watch.look(atPictureFrom: 1.2) == .shows)
    }

    @Test func closingIsReportedOnce() {
        let window = Window()
        let watch = watch(window)
        window.set(nil)
        #expect(watch.look() == .doesNotShow && watch.look() == .doesNotShow)
        #expect(window.seen == [.closed])
    }
}

@Suite(.serialized) struct LiveChangeTests {
    @Test func placesOfTheWindowReachTheApp() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        let events = rig.collectEvents()
        try await rig.begin()
        let place = WindowPlace(frame: CGRect(x: 1, y: 2, width: 3, height: 4), isVisible: false)
        rig.source.moveWindow(to: place)
        await rig.advance(0.5)
        _ = try await rig.session.stop()
        #expect(await events.value.contains(.window(place)))
    }

    @Test func theMicrophoneCanBeChangedWhileRecording() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(3)
        try await rig.session.useMicrophone("other")
        #expect(rig.source.microphoneID == "other")
        await rig.advance(12)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(await events.value.warnings.isEmpty)
        #expect(abs(movie.audioEnds[0] - 15) < 0.03)
        #expect(movie.beeps(track: 0).count >= 14)
    }

    @Test func aMutedMicrophoneRecordsSilenceWithoutWarning() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration())
        let events = rig.collectEvents()
        try await rig.begin()
        await rig.advance(3)
        await rig.session.setMicrophoneMuted(true)
        await rig.advance(12)
        await rig.session.setMicrophoneMuted(false)
        await rig.advance(3)
        let movie = try await Movie(try await rig.session.stop().url)
        #expect(await events.value.warnings.isEmpty)
        let beeps = movie.beeps(track: 0)
        #expect(beeps.contains { $0 < 3 } && beeps.contains { $0 > 15 } && !beeps.contains { $0 > 3.2 && $0 < 14.9 })
        #expect(abs(movie.audioEnds[0] - 18) < 0.03)
    }

    @Test func withoutAMicrophoneTrackThereIsNothingToChange() async throws {
        let library = try TemporaryLibrary()
        let rig = Rig(library.configuration(microphone: false))
        try await rig.begin()
        await #expect(throws: RecordingError.noMicrophone) { try await rig.session.useMicrophone("other") }
        await rig.session.cancel()
    }
}
