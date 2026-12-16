import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import Synchronization
import Testing

@testable import CameraKit

struct SyntheticFrameSourceTests {
    @Test func theFigureMovesAndIsRepeatable() throws {
        let source = SyntheticFrameSource(width: 320, height: 180)
        let start = try #require(source.makeFrame(index: 0, time: .zero)).pixelBuffer
        let again = try #require(source.makeFrame(index: 0, time: .zero)).pixelBuffer
        let later = try #require(source.makeFrame(index: 30, time: .zero)).pixelBuffer
        let row = { (buffer: CVPixelBuffer) in (0..<320).map { pixel(buffer, $0, 150) } }
        #expect(row(start) == row(again))
        #expect(row(start) != row(later))
    }

    @Test func anImageFillsTheFrame() throws {
        // Square picture in a wide frame: the green strips at top and bottom are cropped.
        let square = picture(width: 100, height: 100) { _, y in
            (20..<80).contains(y) ? Pixel(red: 255, green: 0, blue: 0) : Pixel(red: 0, green: 255, blue: 0)
        }
        let source = SyntheticFrameSource(content: .image(try #require(cgImage(square))), width: 320, height: 160)
        let frame = try #require(source.makeFrame(index: 0, time: .zero)).pixelBuffer
        for (x, y) in [(0, 2), (319, 2), (0, 157), (160, 80)] {
            #expect(pixel(frame, x, y).isClose(to: Pixel(red: 255, green: 0, blue: 0)))
        }
    }

    @Test func framesArriveOnTheQueueWithRisingTimesUntilStop() async throws {
        let source = SyntheticFrameSource(width: 64, height: 36)
        let queue = DispatchQueue(label: "test")
        let times = Recorder<Double>()
        let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        try source.start(
            on: queue,
            onFrame: {
                dispatchPrecondition(condition: .onQueue(queue))
                times.append($0.time.seconds)
            },
            onEvent: { _ in }
        )
        #expect(await eventually { times.values.count >= 10 })
        source.stop()
        queue.sync {}
        let values = times.values
        #expect(values == values.sorted() && values[0] >= start)
        // Never faster than 30 fps; slower is possible on a busy machine.
        #expect(values[9] - values[0] > 0.25)
        try await Task.sleep(for: .milliseconds(100))
        #expect(times.values.count == values.count)
    }
}

/// Plays the part of AVFoundation.
private final class FakeCamera: CameraHardware {
    struct State {
        var openedIDs: [String?] = []
        var isOpen = false
        var failsToOpen = false
        var onChange: (@Sendable (CameraHardwareChange) -> Void)?
        var onFrame: (@Sendable (CameraFrame) -> Void)?
        var onPortrait: (@Sendable (Bool) -> Void)?
    }
    let state = Mutex(State())
    let isAuthorized: Bool

    init(isAuthorized: Bool = true) { self.isAuthorized = isAuthorized }

    func open(
        deviceID: String?,
        queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onPortrait: @escaping @Sendable (Bool) -> Void
    ) throws -> String {
        try state.withLock {
            $0.openedIDs.append(deviceID)
            if $0.failsToOpen { throw CameraSourceError.cannotOpenCamera }
            $0.isOpen = true
            $0.onFrame = onFrame
            $0.onPortrait = onPortrait
            return deviceID ?? "default-camera"
        }
    }

    func close() { state.withLock { $0.isOpen = false } }
    func watch(_ onChange: @escaping @Sendable (CameraHardwareChange) -> Void) {
        state.withLock { $0.onChange = onChange }
    }
    func unwatch() { state.withLock { $0.onChange = nil } }

    func report(_ change: CameraHardwareChange) { state.withLock { $0.onChange }?(change) }
    var isOpen: Bool { state.withLock { $0.isOpen } }
    var openCount: Int { state.withLock { $0.openedIDs.count } }
}

struct CaptureSessionFrameSourceTests {
    private let events = Recorder<CameraSourceEvent>()
    private let queue = DispatchQueue(label: "test")

    private func start(_ source: CaptureSessionFrameSource) throws {
        try source.start(on: queue, onFrame: { _ in }, onEvent: { [events] in events.append($0) })
    }

    @Test func withoutPermissionTheCameraIsNotTouched() {
        let camera = FakeCamera(isAuthorized: false)
        let source = CaptureSessionFrameSource(deviceID: nil, camera: camera)
        #expect(throws: CameraSourceError.notAuthorized) { try start(source) }
        #expect(camera.openCount == 0)
    }

    @Test func theSameCameraContinuesAfterReplugging() async throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: nil, camera: camera)
        try start(source)
        camera.report(.disconnected("some-other-camera"))
        camera.report(.disconnected("default-camera"))
        #expect(await eventually { events.values == [.disconnected] })
        #expect(!camera.isOpen)
        camera.report(.connected("some-other-camera"))
        camera.report(.connected("default-camera"))
        #expect(await eventually { events.values == [.disconnected, .reconnected] })
        #expect(camera.isOpen)
        #expect(camera.state.withLock { $0.openedIDs } == [nil, "default-camera"])
        source.stop()
        #expect(!camera.isOpen)
    }

    @Test func stoppingWhileUnpluggedKeepsTheCameraOff() async throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: "usb", camera: camera)
        try start(source)
        let report = try #require(camera.state.withLock { $0.onChange })
        report(.disconnected("usb"))
        #expect(await eventually { events.values == [.disconnected] })
        source.stop()
        // A notification that was already on its way.
        report(.connected("usb"))
        source.stop()
        #expect(!camera.isOpen && camera.openCount == 1)
    }

    @Test func anErrorRestartsOnceThenGivesUp() async throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: "usb", camera: camera)
        try start(source)
        camera.report(.stoppedWithError)
        #expect(await eventually { camera.openCount == 2 && camera.isOpen })
        #expect(events.values.isEmpty)
        camera.report(.stoppedWithError)
        #expect(await eventually { events.values == [.failed] })
        #expect(!camera.isOpen)
        source.stop()
    }

    @Test func aFailedStartLeavesNothingRunning() throws {
        let camera = FakeCamera()
        camera.state.withLock { $0.failsToOpen = true }
        let source = CaptureSessionFrameSource(deviceID: "usb", camera: camera)
        #expect(throws: CameraSourceError.cannotOpenCamera) { try start(source) }
        #expect(camera.state.withLock { $0.onChange == nil })
        camera.state.withLock { $0.failsToOpen = false }
        try start(source)
        #expect(camera.isOpen)
        source.stop()
    }

    @Test func portraitIsPassedOn() throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: nil, camera: camera)
        try start(source)
        camera.state.withLock { $0.onPortrait }?(true)
        #expect(events.values == [.systemPortraitChanged(isActive: true)])
        source.stop()
    }
}
