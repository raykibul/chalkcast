import Dispatch
import Foundation
import Synchronization

/// Takes pictures from a camera, applies the background effect and hands the finished frames to any number of consumers.
///
/// All per-frame work runs on one private serial queue. Every method and property can be used from any thread.
///
/// ```swift
/// let pipeline = CameraPipeline(source: CaptureSessionFrameSource(deviceID: nil))
/// pipeline.effect = .blur(strength: 0.5)
/// bubbleView.connect(to: pipeline)
/// try await pipeline.start()
/// ```
public final class CameraPipeline: Sendable {
    /// Identifies a consumer, for `removeConsumer`.
    public struct ConsumerID: Hashable, Sendable {
        fileprivate let value = UUID()
    }

    /// Numbers for the self-test and diagnostics, counted since `start`.
    public struct Statistics: Sendable, Equatable {
        /// Frames handed to consumers.
        public var deliveredFrames = 0
        /// Frames lost because consumers held on to too many earlier ones.
        public var droppedFrames = 0
        /// Frames that used an earlier mask, because of `maskInterval` or because the frame before took too long.
        public var reusedMasks = 0
        /// Time spent per delivered or dropped frame, on average.
        public var averageFrameDuration: Duration = .zero
    }

    private struct State {
        var settings = FrameProcessor.Settings()
        var systemPortraitIsActive = false
        /// Between `.disconnected` or `.failed` and `.reconnected`. Frames that still arrive are ignored.
        var isInterrupted = false
        /// The source gave up, so `start` has to start it again.
        var hasFailed = false
        var consumers: [ConsumerID: @Sendable (CameraFrame) -> Void] = [:]
        var listeners: [UUID: AsyncStream<CameraSourceEvent>.Continuation] = [:]
        var statistics = Statistics()
        var totalDuration: Duration = .zero
        /// Increases on every start and stop, so a late frame or event from an earlier run is recognized.
        var run = 0
    }

    /// Owns what only the frame queue may touch.
    // @unchecked: `processor` is used exclusively on `frameQueue`.
    private final class FrameStage: @unchecked Sendable {
        let processor: FrameProcessor
        init(_ processor: FrameProcessor) { self.processor = processor }
    }

    /// Owns what only the control queue may touch.
    // @unchecked: both variables are used exclusively on `controlQueue`.
    private final class Control: @unchecked Sendable {
        var source: any CameraFrameSource
        var isRunning = false
        init(_ source: any CameraFrameSource) { self.source = source }
    }

    private let frameQueue = DispatchQueue(
        label: "com.raykibul.chalkcast.camera.frames",
        qos: .userInteractive,
        autoreleaseFrequency: .workItem
    )
    private let controlQueue = DispatchQueue(label: "com.raykibul.chalkcast.camera.control", qos: .userInitiated)
    private let state: Mutex<State>
    private let stage: FrameStage
    private let control: Control

    public convenience init(source: any CameraFrameSource) {
        self.init(source: source, processor: FrameProcessor(segmenter: VisionPersonSegmenter()))
    }

    init(source: any CameraFrameSource, processor: sending FrameProcessor) {
        state = Mutex(State())
        stage = FrameStage(processor)
        control = Control(source)
    }

    deinit {
        // The last reference can go away on the frame queue, where stopping a camera would wait for itself.
        controlQueue.async { [control] in control.source.stop() }
        for listener in state.withLock({ $0.listeners.values }) { listener.finish() }
    }

    // MARK: Settings, applied from the next frame on

    /// What happens to the background. While the system Portrait effect is on, `.blur` is kept but not applied, because
    /// the picture is already blurred.
    public var effect: BackgroundEffect {
        get { state.withLock { $0.settings.effect } }
        set { state.withLock { $0.settings.effect = newValue } }
    }

    /// A border around the person. Only drawn with `BackgroundEffect.remove`.
    public var outline: PersonOutline? {
        get { state.withLock { $0.settings.outline } }
        set { state.withLock { $0.settings.outline = newValue } }
    }

    /// Flips the presenter left to right. Replacement backgrounds are not flipped. Applies to every consumer, so the
    /// bubble and a camera-only recording always match. Off by default: what a teacher holds up reads correctly.
    public var isMirrored: Bool {
        get { state.withLock { $0.settings.isMirrored } }
        set { state.withLock { $0.settings.isMirrored = newValue } }
    }

    public var segmentationQuality: SegmentationQuality {
        get { state.withLock { $0.settings.quality } }
        set { state.withLock { $0.settings.quality = newValue } }
    }

    /// How often the person is cut out again. Every second frame by default, which saves much of the camera's CPU use.
    public var maskInterval: MaskInterval {
        get { state.withLock { $0.settings.maskInterval } }
        set { state.withLock { $0.settings.maskInterval = newValue } }
    }

    /// Whether the cut-out follows the edges in the picture, such as hair, instead of being evenly soft. Off by default.
    public var hasFineEdges: Bool {
        get { state.withLock { $0.settings.hasFineEdges } }
        set { state.withLock { $0.settings.hasFineEdges = newValue } }
    }

    /// Set while the source is a `CameraDevice` of the kind `.phone`; nil leaves pictures as they come.
    public var phoneFraming: PhoneFraming? {
        get { state.withLock { $0.settings.phoneFraming } }
        set { state.withLock { $0.settings.phoneFraming = newValue } }
    }

    /// Whether the Portrait effect from Control Center is on for the running camera.
    public var isSystemPortraitActive: Bool { state.withLock { $0.systemPortraitIsActive } }

    public var statistics: Statistics { state.withLock { $0.statistics } }

    // MARK: Running

    /// Turns the camera on. Does nothing when it is already on or waiting for an unplugged camera. After
    /// `CameraSourceEvent.failed` it tries again.
    /// - Throws: `CameraSourceError`. Never causes a permission prompt.
    public func start() async throws {
        try await onControlQueue { pipeline in try pipeline.startSource() }
    }

    /// Turns the camera, and with it the green light, off. Consumers stay connected, but get no more frames
    /// once this returns.
    public func stop() async {
        try? await onControlQueue { pipeline in pipeline.stopSource() }
    }

    /// Switches to another camera, keeping consumers and settings. A running pipeline continues with the new camera; if
    /// that throws, the pipeline is stopped.
    public func setSource(_ source: any CameraFrameSource) async throws {
        try await onControlQueue { pipeline in
            let wasRunning = pipeline.control.isRunning
            pipeline.stopSource()
            pipeline.control.source = source
            if wasRunning { try pipeline.startSource() }
        }
    }

    private func onControlQueue(_ work: @escaping @Sendable (CameraPipeline) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            controlQueue.async { continuation.resume(with: Result { try work(self) }) }
        }
    }

    private func startSource() throws {
        if control.isRunning {
            guard state.withLock({ $0.hasFailed }) else { return }
            stopSource()
        }
        let run = beginRun()
        frameQueue.async { [stage] in stage.processor.reset() }
        try control.source.start(
            on: frameQueue,
            onFrame: { [weak self] frame in self?.process(frame, run: run) },
            // In line with the frames: one that is being worked on is delivered before the event, never after it.
            onEvent: { [weak self, frameQueue] event in
                frameQueue.async { [weak self] in self?.handle(event, run: run) }
            }
        )
        control.isRunning = true
    }

    private func stopSource() {
        guard control.isRunning else { return }
        control.isRunning = false
        control.source.stop()
        state.withLock {
            $0.run += 1
            $0.systemPortraitIsActive = false
        }
        // Let a frame that is being worked on finish, so nothing arrives after `stop`.
        frameQueue.sync {}
    }

    private func beginRun() -> Int {
        state.withLock {
            $0.run += 1
            $0.statistics = Statistics()
            $0.totalDuration = .zero
            $0.systemPortraitIsActive = false
            $0.isInterrupted = false
            $0.hasFailed = false
            return $0.run
        }
    }

    // MARK: Output

    /// Adds a receiver of finished, full-size frames (BGRA, premultiplied alpha, sRGB).
    ///
    /// `handler` runs on the pipeline's queue: return quickly, and hand slow work to another queue. Keeping a few
    /// buffers is fine; holding more than about a dozen makes the pipeline drop frames. With `.remove` the frames are
    /// transparent, which a video file cannot store: choose a replacement background for camera-only recordings.
    @discardableResult
    public func addConsumer(_ handler: @escaping @Sendable (CameraFrame) -> Void) -> ConsumerID {
        let id = ConsumerID()
        state.withLock { $0.consumers[id] = handler }
        return id
    }

    /// Stops sending frames to a consumer. One that is being handled right now may still finish.
    public func removeConsumer(_ id: ConsumerID) {
        state.withLock { _ = $0.consumers.removeValue(forKey: id) }
    }

    /// Camera events from now on. After `.disconnected` and `.failed` no consumer gets a frame until `.reconnected` or the
    /// next `start`, so it is safe to clear the bubble then. Each call returns an independent stream that lasts as long as the pipeline.
    public func events() -> AsyncStream<CameraSourceEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: CameraSourceEvent.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.listeners.removeValue(forKey: id) }
        }
        state.withLock { $0.listeners[id] = continuation }
        return stream
    }

    private func handle(_ event: CameraSourceEvent, run: Int) {
        dispatchPrecondition(condition: .onQueue(frameQueue))
        var events = [event]
        let listeners = state.withLock { state -> [AsyncStream<CameraSourceEvent>.Continuation] in
            guard state.run == run else { return [] }
            switch event {
            case .systemPortraitChanged(let isActive):
                if isActive == state.systemPortraitIsActive { events = [] }
                state.systemPortraitIsActive = isActive
            case .disconnected, .failed:
                state.isInterrupted = true
                state.hasFailed = event == .failed
                // Unknown until the camera is back. Assuming it is off keeps the app's own blur on.
                if state.systemPortraitIsActive { events.insert(.systemPortraitChanged(isActive: false), at: 0) }
                state.systemPortraitIsActive = false
            case .reconnected:
                state.isInterrupted = false
                state.hasFailed = false
                stage.processor.reset()
            }
            return Array(state.listeners.values)
        }
        for listener in listeners {
            for event in events { listener.yield(event) }
        }
    }

    private func process(_ frame: CameraFrame, run: Int) {
        dispatchPrecondition(condition: .onQueue(frameQueue))
        let settings = state.withLock { state -> FrameProcessor.Settings? in
            // Nobody is watching: save the energy.
            guard state.run == run, !state.isInterrupted, !state.consumers.isEmpty else { return nil }
            var settings = state.settings
            if state.systemPortraitIsActive, case .blur = settings.effect { settings.effect = .none }
            return settings
        }
        guard let settings else { return }
        let output = stage.processor.process(frame.pixelBuffer, settings: settings)
        let consumers = state.withLock { state -> [@Sendable (CameraFrame) -> Void] in
            guard state.run == run else { return [] }
            state.totalDuration += output.duration
            if output.pixelBuffer == nil {
                state.statistics.droppedFrames += 1
            } else {
                state.statistics.deliveredFrames += 1
            }
            if output.reusedMask { state.statistics.reusedMasks += 1 }
            let count = state.statistics.deliveredFrames + state.statistics.droppedFrames
            state.statistics.averageFrameDuration = state.totalDuration / count
            return Array(state.consumers.values)
        }
        guard let pixelBuffer = output.pixelBuffer else { return }
        let finished = CameraFrame(pixelBuffer: pixelBuffer, time: frame.time)
        for consumer in consumers { consumer(finished) }
    }
}
