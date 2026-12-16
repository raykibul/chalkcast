import CoreGraphics
import CoreMedia
import Foundation
import Synchronization

/// Where the recorded window is.
public struct WindowPlace: Sendable, Equatable {
    /// In points, in the global space with the origin at the top left of the main display.
    public var frame: CGRect
    /// False while the window is minimized, on another desktop, or its app is hidden. The video then keeps showing the
    /// last picture.
    public var isVisible: Bool

    public init(frame: CGRect, isVisible: Bool) {
        self.frame = frame
        self.isVisible = isVisible
    }

    /// The window as it is now, or nil once it is gone. A closed window that its app keeps for later counts as hidden;
    /// nothing tells them apart. Fast enough for every frame, and needs no permission.
    public static func current(of id: CGWindowID) -> WindowPlace? {
        func info(_ options: CGWindowListOption, _ relative: CGWindowID) -> [String: Any]? {
            let list = CGWindowListCopyWindowInfo(options, relative) as? [[String: Any]]
            return list?.first { $0[kCGWindowNumber as String] as? CGWindowID == id }
        }
        // Asking for one window is quick, but finds it only on the screen.
        guard let window = info(.optionIncludingWindow, id) ?? info(.optionAll, kCGNullWindowID),
            let bounds = window[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        return WindowPlace(frame: frame, isVisible: window[kCGWindowIsOnscreen as String] as? Bool ?? false)
    }
}

/// Which part of which display shows the window, and where that goes in a video whose size never changes.
struct WindowLayout: Sendable, Equatable {
    struct Display: Sendable, Equatable {
        var id: CGDirectDisplayID
        var frame: CGRect

        static func connected() -> [Display] {
            var count: UInt32 = 0
            CGGetActiveDisplayList(0, nil, &count)
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetActiveDisplayList(count, &ids, &count)
            return ids.prefix(Int(count)).map { Display(id: $0, frame: CGDisplayBounds($0)) }
        }
    }

    var displayID: CGDirectDisplayID
    /// In points, relative to the display.
    var sourceRect: CGRect
    /// In pixels of the video.
    var destinationRect: CGRect

    /// Fits the whole window into the video, centered. Parts beyond the edge of the display stay black. Nil when no
    /// display shows any of it.
    init?(window: CGRect, displays: [Display], videoSize: CGSize) {
        func shared(_ display: Display) -> CGRect {
            let shared = display.frame.intersection(window)
            return shared.isNull ? .zero : shared
        }
        func area(_ rect: CGRect) -> CGFloat { rect.width * rect.height }
        guard window.width >= 1, window.height >= 1,
            let display = displays.max(by: { area(shared($0)) < area(shared($1)) })
        else { return nil }
        let seen = shared(display)
        guard seen.width >= 1, seen.height >= 1 else { return nil }
        let scale = min(videoSize.width / window.width, videoSize.height / window.height)
        let margin = CGPoint(
            x: (videoSize.width - window.width * scale) / 2,
            y: (videoSize.height - window.height * scale) / 2
        )
        displayID = display.id
        sourceRect = seen.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        destinationRect = CGRect(
            x: margin.x + (seen.minX - window.minX) * scale,
            y: margin.y + (seen.minY - window.minY) * scale,
            width: seen.width * scale,
            height: seen.height * scale
        )
    }
}

/// Watches the recorded window and holds back pictures that do not show it.
///
/// It looks at every frame, because anything that happens to the window also changes the picture, and four times a second
/// for what happens without one.
final class WindowWatch: Sendable {
    enum Change: Sendable, Equatable {
        case moved(WindowPlace)
        case closed
    }

    enum Picture: Sendable, Equatable {
        case shows
        case doesNotShow
        /// Taken about when the window came back, so it may be from before. Only worth something if no other follows.
        case mayShow
    }

    /// The window server may tell of a window before it is in a picture.
    static let settlingTime = 0.1

    private struct State {
        var place: WindowPlace
        /// Where the window was for the stream's current settings.
        var shownFrame: CGRect
        var isClosed = false
        /// The stream is being turned to another display and may show anything.
        var isTurning = false
        var isShown = true
        /// Pictures taken from then on show the window. In seconds of the host clock.
        var settled = -Double.infinity
    }

    private let id: CGWindowID
    private let find: @Sendable (CGWindowID) -> WindowPlace?
    private let now: @Sendable () -> Double
    private let state: Mutex<State>
    private let report: @Sendable (Change) -> Void

    init(
        id: CGWindowID,
        place: WindowPlace,
        find: @escaping @Sendable (CGWindowID) -> WindowPlace? = WindowPlace.current,
        now: @escaping @Sendable () -> Double = { CMClockGetHostTimeClock().time.seconds },
        report: @escaping @Sendable (Change) -> Void
    ) {
        self.id = id
        self.find = find
        self.now = now
        self.report = report
        state = Mutex(State(place: place, shownFrame: place.frame))
    }

    var place: WindowPlace { state.withLock { $0.place } }

    func setShownFrame(_ frame: CGRect) { state.withLock { $0.shownFrame = frame } }

    func setTurning(_ isTurning: Bool) { state.withLock { $0.isTurning = isTurning } }

    /// Looks at the window, and returns whether the picture that was taken then, or now, shows it.
    @discardableResult
    func look(atPictureFrom time: Double? = nil) -> Picture {
        let found = find(id)
        let now = now()
        let (change, picture) = state.withLock { state -> (Change?, Picture) in
            guard !state.isClosed else { return (nil, .doesNotShow) }
            guard let found else {
                state.isClosed = true
                return (.closed, .doesNotShow)
            }
            let change = found == state.place ? nil : Change.moved(found)
            state.place = found
            // A moving window is cut off a little until the stream has followed it. One that jumped is not there at all.
            let seen = found.frame.intersection(state.shownFrame)
            let isThere = seen.width * seen.height >= found.frame.width * found.frame.height / 2
            let isShown = found.isVisible && !state.isTurning && isThere
            if isShown, !state.isShown { state.settled = now + Self.settlingTime }
            state.isShown = isShown
            guard isShown else { return (change, .doesNotShow) }
            return (change, (time ?? now) >= state.settled ? .shows : .mayShow)
        }
        if let change { report(change) }
        return picture
    }
}
