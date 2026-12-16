import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Foundation
import Synchronization
import Testing

@testable import CameraKit

/// A source driven by the test.
private final class ManualSource: CameraFrameSource {
    private struct Client {
        let queue: DispatchQueue
        let onFrame: @Sendable (CameraFrame) -> Void
        let onEvent: @Sendable (CameraSourceEvent) -> Void
    }
    private let client = Mutex<Client?>(nil)
    private let last = Mutex<Client?>(nil)
    private let error: CameraSourceError?
    let starts = Recorder<Bool>()
    let stops = Recorder<Bool>()

    init(error: CameraSourceError? = nil) { self.error = error }

    var isRunning: Bool { client.withLock { $0 != nil } }

    func start(
        on queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onEvent: @escaping @Sendable (CameraSourceEvent) -> Void
    ) throws {
        if let error { throw error }
        let new = Client(queue: queue, onFrame: onFrame, onEvent: onEvent)
        client.withLock { $0 = new }
        last.withLock { $0 = new }
        starts.append(true)
    }

    func stop() {
        client.withLock { $0 = nil }
        stops.append(true)
    }

    /// Sends a frame and waits until it is processed, even after `stop`, like a camera with a frame on its way.
    func send(_ color: Pixel = Pixel(red: 10, green: 200, blue: 90), time: CMTime = .zero) {
        send(CameraFrame(pixelBuffer: picture { _, _ in color }, time: time))
    }

    func send(_ frame: CameraFrame) {
        guard let client = last.withLock({ $0 }) else { return }
        client.queue.sync { client.onFrame(frame) }
    }

    /// Sends a frame without waiting for it.
    func post() {
        let frame = CameraFrame(pixelBuffer: picture { _, _ in .clear }, time: .zero)
        guard let client = last.withLock({ $0 }) else { return }
        client.queue.async { client.onFrame(frame) }
    }

    func send(_ event: CameraSourceEvent) { last.withLock { $0 }?.onEvent(event) }
}

/// Waits for a signal before it answers.
private final class BlockingSegmenter: PersonSegmenting {
    var usesFastQuality = false
    let entered = Recorder<Bool>()
    let proceed = DispatchSemaphore(value: 0)

    func mask(for picture: CVPixelBuffer) throws -> CVPixelBuffer? {
        entered.append(true)
        proceed.wait()
        return nil
    }
}

private func makePipeline(_ source: any CameraFrameSource, mask: sending CVPixelBuffer? = nil) -> CameraPipeline {
    CameraPipeline(source: source, processor: FrameProcessor(segmenter: FakeSegmenter(mask)))
}

struct CameraPipelineTests {
    @Test func everyConsumerGetsFullSizeFramesOffTheMainThread() async throws {
        let source = ManualSource()
        let pipeline = makePipeline(source)
        let first = Recorder<CameraFrame>()
        let second = Recorder<CameraFrame>()
        let onMain = Recorder<Bool>()
        pipeline.addConsumer {
            first.append($0)
            onMain.append(Thread.isMainThread)
        }
        let id = pipeline.addConsumer { second.append($0) }
        try await pipeline.start()
        source.send(time: CMTime(value: 7, timescale: 30))
        pipeline.removeConsumer(id)
        source.send()

        #expect(first.values.count == 2 && second.values.count == 1)
        #expect(onMain.values == [false, false])
        let frame = try #require(second.values.first)
        #expect(frame.time == CMTime(value: 7, timescale: 30))
        #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == 320 && CVPixelBufferGetHeight(frame.pixelBuffer) == 180)
        #expect(pixel(frame.pixelBuffer, 100, 100).isClose(to: Pixel(red: 10, green: 200, blue: 90)))
        #expect(pipeline.statistics.deliveredFrames == 2)
        await pipeline.stop()
    }

    @Test func settingsApplyWhileRunning() async throws {
        let source = ManualSource()
        let pipeline = makePipeline(source, mask: maskBuffer { x, _ in x < 160 ? 255 : 0 })
        let frames = Recorder<CameraFrame>()
        pipeline.addConsumer { frames.append($0) }
        try await pipeline.start()
        source.send()
        pipeline.effect = .remove
        source.send()
        pipeline.isMirrored = true
        source.send()
        let alphas = frames.values.map { [pixel($0.pixelBuffer, 20, 90).alpha, pixel($0.pixelBuffer, 300, 90).alpha] }
        #expect(alphas == [[255, 255], [255, 0], [0, 255]])
        await pipeline.stop()
    }

    @Test func noFramesAfterStopAndNoneFromTheOldCameraAfterSwitching() async throws {
        let old = ManualSource()
        let new = ManualSource()
        let pipeline = makePipeline(old)
        let frames = Recorder<CameraFrame>()
        pipeline.addConsumer { frames.append($0) }
        try await pipeline.start()
        try await pipeline.start()
        old.send()
        try await pipeline.setSource(new)
        #expect(!old.isRunning && new.isRunning)
        old.send()
        #expect(frames.values.count == 1)
        new.send()
        #expect(frames.values.count == 2)
        await pipeline.stop()
        new.send()
        #expect(frames.values.count == 2 && !new.isRunning)
        try await pipeline.setSource(old)
        #expect(!old.isRunning, "switching cameras must not turn a stopped camera on")
    }

    @Test func aFailedStartCanBeRepeatedWithAnotherCamera() async throws {
        let pipeline = makePipeline(ManualSource(error: .notAuthorized))
        await #expect(throws: CameraSourceError.notAuthorized) { try await pipeline.start() }
        let working = ManualSource()
        try await pipeline.setSource(working)
        try await pipeline.start()
        #expect(working.isRunning)
        await pipeline.stop()
    }

    @Test func blurPausesWhileSystemPortraitIsOn() async throws {
        let source = ManualSource()
        let pipeline = makePipeline(source)
        let stripes = CameraFrame(
            pixelBuffer: picture { x, _ in
                (x / 4).isMultiple(of: 2) ? Pixel(red: 255, green: 255, blue: 255) : Pixel(red: 0, green: 0, blue: 0)
            },
            time: .zero
        )
        let isSharp = Recorder<Bool>()
        pipeline.addConsumer { isSharp.append(pixel($0.pixelBuffer, 161, 90).red > 250) }
        pipeline.effect = .blur(strength: 1)
        var events = pipeline.events().makeAsyncIterator()
        try await pipeline.start()

        source.send(stripes)
        for isActive in [true, false] {
            source.send(.systemPortraitChanged(isActive: isActive))
            #expect(await events.next() == .systemPortraitChanged(isActive: isActive))
            #expect(pipeline.isSystemPortraitActive == isActive)
            source.send(stripes)
        }
        #expect(isSharp.values == [false, true, false])
        #expect(pipeline.effect == .blur(strength: 1))
        await pipeline.stop()
    }

    /// Segmentation holds a frame while the camera goes away, as Vision does on a slow Mac.
    @Test func noFrameArrivesAfterTheDisconnectEvent() async throws {
        let source = ManualSource()
        let segmenter = BlockingSegmenter()
        let (entered, proceed) = (segmenter.entered, segmenter.proceed)
        let pipeline = CameraPipeline(source: source, processor: FrameProcessor(segmenter: segmenter))
        pipeline.effect = .remove
        let frames = Recorder<Bool>()
        pipeline.addConsumer { _ in frames.append(true) }
        var events = pipeline.events().makeAsyncIterator()
        try await pipeline.start()

        source.post()
        #expect(await eventually { entered.values.count == 1 })
        source.send(.disconnected)
        // A frame the old camera still had on its way.
        source.post()
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            proceed.signal()
            proceed.signal()
        }
        #expect(await events.next() == .disconnected)
        #expect(frames.values.count == 1, "the held frame comes before the event")
        source.send()
        #expect(frames.values.count == 1)

        proceed.signal()
        source.send(.reconnected)
        #expect(await events.next() == .reconnected)
        source.send()
        #expect(frames.values.count == 2)
        await pipeline.stop()
    }

    @Test func noFrameArrivesAfterStop() async throws {
        let source = ManualSource()
        let pipeline = makePipeline(source)
        let (begun, finished) = (Recorder<Bool>(), Recorder<Bool>())
        let proceed = DispatchSemaphore(value: 0)
        pipeline.addConsumer { _ in
            begun.append(true)
            proceed.wait()
            finished.append(true)
        }
        try await pipeline.start()
        source.post()
        #expect(await eventually { begun.values.count == 1 })
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            proceed.signal()
        }
        await pipeline.stop()
        #expect(finished.values.count == 1, "stop waits for the frame that is being delivered")
        source.send()
        #expect(begun.values.count == 1)
    }

    @Test func startTriesAgainAfterAFailure() async throws {
        let source = ManualSource()
        let pipeline = makePipeline(source)
        let frames = Recorder<Bool>()
        pipeline.addConsumer { _ in frames.append(true) }
        var events = pipeline.events().makeAsyncIterator()
        try await pipeline.start()
        source.send(.failed)
        #expect(await events.next() == .failed)
        source.send()
        #expect(frames.values.isEmpty)
        try await pipeline.start()
        #expect(source.starts.values.count == 2 && source.stops.values.count == 1 && source.isRunning)
        source.send()
        #expect(frames.values.count == 1)
        // Running again, so another call changes nothing.
        try await pipeline.start()
        #expect(source.starts.values.count == 2)
        await pipeline.stop()
    }

    @Test func releasingThePipelineTurnsTheCameraOff() async throws {
        let source = ManualSource()
        var pipeline: CameraPipeline? = makePipeline(source)
        try await pipeline?.start()
        pipeline = nil
        #expect(await eventually { !source.isRunning })
    }

    /// The whole chain with Vision, as the app's self-test would run it.
    @Test func syntheticCameraRunsThroughTheRealPipeline() async throws {
        let pipeline = CameraPipeline(source: SyntheticFrameSource(content: .emptyRoom, width: 640, height: 360))
        pipeline.effect = .remove
        let frames = Recorder<Pixel>()
        pipeline.addConsumer { frames.append(pixel($0.pixelBuffer, 320, 180)) }
        try await pipeline.start()
        #expect(await eventually { frames.values.count >= 5 })
        await pipeline.stop()
        #expect(frames.values.allSatisfy { $0 == .clear })
    }
}
