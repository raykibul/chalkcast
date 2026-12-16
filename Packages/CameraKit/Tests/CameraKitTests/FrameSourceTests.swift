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
        var portraitIsActive = false
        var queue: DispatchQueue?
        /// One entry per successful opening.
        var handlers: [CameraHardwareHandlers] = []
    }
    let state = Mutex(State())
    let isAuthorized: Bool

    init(isAuthorized: Bool = true) { self.isAuthorized = isAuthorized }

    func open(
        deviceID: String?,
        queue: DispatchQueue,
        handlers: CameraHardwareHandlers
    ) throws -> String {
        let portraitIsActive = try state.withLock {
            $0.openedIDs.append(deviceID)
            if $0.failsToOpen { throw CameraSourceError.cannotOpenCamera }
            $0.isOpen = true
            $0.queue = queue
            $0.handlers.append(handlers)
            return $0.portraitIsActive
        }
        handlers.onPortrait(portraitIsActive)
        return deviceID ?? "default-camera"
    }

    func close() { state.withLock { $0.isOpen = false } }
    func watch(_ onChange: @escaping @Sendable (CameraHardwareChange) -> Void) {
        state.withLock { $0.onChange = onChange }
    }
    func unwatch() { state.withLock { $0.onChange = nil } }

    func report(_ change: CameraHardwareChange) { state.withLock { $0.onChange }?(change) }
    /// What opening number `index` reports through.
    func handlers(_ index: Int) -> CameraHardwareHandlers { state.withLock { $0.handlers[index] } }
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
        camera.handlers(0).onError()
        #expect(await eventually { camera.openCount == 2 && camera.isOpen })
        #expect(events.values.isEmpty)
        camera.handlers(1).onError()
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
        camera.handlers(0).onPortrait(true)
        #expect(events.values == [.systemPortraitChanged(isActive: true)])
        source.stop()
    }

    @Test func aSecondErrorOfTheOldSessionIsIgnored() async throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: "usb", camera: camera)
        try start(source)
        camera.handlers(0).onError()
        camera.handlers(0).onError()
        #expect(await eventually { camera.openCount == 2 })
        camera.handlers(0).onError()
        // Handled after everything above, on the same queue.
        camera.report(.disconnected("usb"))
        #expect(await eventually { !events.values.isEmpty })
        #expect(events.values == [.disconnected])
        source.stop()
    }

    @Test func nothingComesFromACameraThatWasClosed() async throws {
        let camera = FakeCamera()
        let source = CaptureSessionFrameSource(deviceID: "usb", camera: camera)
        let frames = Recorder<CameraFrame>()
        try source.start(on: queue, onFrame: { frames.append($0) }, onEvent: { [events] in events.append($0) })
        let frame = CameraFrame(pixelBuffer: picture { _, _ in .clear }, time: .zero)
        camera.handlers(0).onFrame(frame)
        camera.report(.disconnected("usb"))
        #expect(await eventually { events.values == [.disconnected] })
        camera.handlers(0).onFrame(frame)
        camera.handlers(0).onPortrait(true)
        #expect(frames.values.count == 1 && events.values == [.disconnected])
        camera.report(.connected("usb"))
        #expect(await eventually { events.values.count == 2 })
        camera.handlers(0).onFrame(frame)
        #expect(frames.values.count == 1)
        camera.handlers(1).onFrame(frame)
        #expect(frames.values.count == 2)
        source.stop()
    }

    /// Portrait was on, the camera goes away and comes back with Portrait off: the app has to blur again.
    @Test(arguments: [true, false]) func blurReturnsWhenPortraitEndedWhileTheCameraWasAway(unplugged: Bool) async throws
    {
        let camera = FakeCamera()
        camera.state.withLock { $0.portraitIsActive = true }
        let pipeline = CameraPipeline(
            source: CaptureSessionFrameSource(deviceID: "usb", camera: camera),
            processor: FrameProcessor(segmenter: FakeSegmenter(nil))
        )
        pipeline.effect = .blur(strength: 1)
        let isSharp = Recorder<Bool>()
        pipeline.addConsumer { isSharp.append(pixel($0.pixelBuffer, 161, 90).red > 250) }
        let stripes = CameraFrame(
            pixelBuffer: picture { x, _ in
                (x / 4).isMultiple(of: 2) ? Pixel(red: 255, green: 255, blue: 255) : Pixel(red: 0, green: 0, blue: 0)
            },
            time: .zero
        )
        try await pipeline.start()
        #expect(await eventually { pipeline.isSystemPortraitActive })
        let queue = try #require(camera.state.withLock { $0.queue })
        queue.sync { camera.handlers(0).onFrame(stripes) }

        camera.state.withLock { $0.portraitIsActive = false }
        if unplugged {
            camera.report(.disconnected("usb"))
            camera.report(.connected("usb"))
        } else {
            camera.handlers(0).onError()
        }
        #expect(await eventually { camera.state.withLock { $0.handlers.count } == 2 })
        // The very first frame already has to be blurred. After unplugging, frames count from `.reconnected` on.
        #expect(
            await eventually {
                queue.sync { camera.handlers(1).onFrame(stripes) }
                return isSharp.values.count >= 2
            }
        )
        #expect(isSharp.values.prefix(2) == [true, false])
        #expect(!pipeline.isSystemPortraitActive)
        await pipeline.stop()
    }
}

@Suite struct HostTimeTests {
    /// Sound and picture fit together only if both have the time of the Mac's clock.
    @Test func framesAreMovedToTheClockOfTheMac() throws {
        let host = CMClockGetHostTimeClock()
        let device = try CMTimebase(sourceClock: host)
        try device.setTime(CMTime(value: 5, timescale: 1))
        try device.setRate(1)
        let converted = HostTime.convert(device.time, from: device)
        #expect(abs((converted - CMClockGetTime(host)).seconds) < 0.1)

        let time = CMTime(value: 7, timescale: 1)
        #expect(HostTime.convert(time, from: nil) == time)
    }
}
