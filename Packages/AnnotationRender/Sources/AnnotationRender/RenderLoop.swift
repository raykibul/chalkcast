import CoreVideo
import Foundation
import QuartzCore
import Synchronization

/// Draws the latest scene on a thread of its own, in step with the display, and only while there is something to draw.
///
/// The main thread hands over a frame with `submit`; it never waits for the GPU or for a drawable.
///
/// `@unchecked Sendable`: `mailbox` is the only state shared between threads and is protected by its mutex.
/// `renderer`, `layer`, `link` and the variables below them are used only on `thread` once it has started.
final class RenderLoop: NSObject, @unchecked Sendable {
    struct Frame: Sendable {
        var scene: CanvasScene
        var viewport: CanvasViewport
    }

    private struct Mailbox {
        var frame: Frame?
        /// The frame has not been drawn yet.
        var isNew = false
    }

    private let mailbox = Mutex(Mailbox())
    private let renderer: any CanvasRenderer
    private let layer: CALayer
    /// Called on the render thread when the last fading stroke is gone.
    private let onAnimationEnd: @Sendable () -> Void
    private var thread: Thread?

    private var link: CADisplayLink?
    private var wasAnimating = false

    init(renderer: any CanvasRenderer, layer: CALayer, onAnimationEnd: @escaping @Sendable () -> Void) {
        self.renderer = renderer
        self.layer = layer
        self.onAnimationEnd = onAnimationEnd
    }

    // MARK: Any thread

    func submit(_ frame: Frame) {
        mailbox.withLock { $0 = Mailbox(frame: frame, isNew: true) }
        performOnThread(#selector(wake))
    }

    /// Starts drawing in step with a display link made with this object as target and `tick` as selector. Replaces
    /// the link used before.
    func start(with link: CADisplayLink) {
        if thread == nil {
            let thread = Thread { [self] in
                // Keeps the run loop alive while there is no display link.
                RunLoop.current.add(NSMachPort(), forMode: .common)
                CFRunLoopRun()
                _ = self
            }
            thread.name = "Chalkcast canvas"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }
        performOnThread(#selector(use), with: link)
    }

    /// Stops drawing until `start` is called again.
    func pause() { performOnThread(#selector(use), with: nil) }

    /// Ends the thread for good.
    func shutDown() {
        performOnThread(#selector(finish))
    }

    private func performOnThread(_ selector: Selector, with object: Any? = nil) {
        guard let thread else { return }
        perform(selector, on: thread, with: object, waitUntilDone: false)
    }

    // MARK: Render thread

    @objc private func use(_ newLink: CADisplayLink?) {
        link?.invalidate()
        link = newLink
        link?.add(to: .current, forMode: .common)
        // A layer that was off screen may have lost its content.
        mailbox.withLock { $0.isNew = $0.frame != nil }
    }

    @objc private func wake() { link?.isPaused = false }

    @objc private func finish() {
        link?.invalidate()
        link = nil
        CFRunLoopStop(CFRunLoopGetCurrent())
    }

    @objc func tick(_ link: CADisplayLink) {
        // A `submit` after this point queues a `wake`, which runs after this method and undoes the pause.
        autoreleasepool { link.isPaused = !step(at: CACurrentMediaTime()) }
    }

    /// Draws if needed. Returns false when nothing was left to do and the display link can stop.
    func step(at time: TimeInterval) -> Bool {
        let (frame, isNew) = mailbox.withLock { box in
            defer { box.isNew = false }
            return (box.frame, box.isNew)
        }
        // Nothing can be drawn at zero size. A resize submits a new frame.
        guard let frame, !frame.viewport.isEmpty else { return false }
        let isAnimating = frame.scene.live.isAnimating(at: time)
        // One more frame after the end removes the last faint remains.
        guard isNew || isAnimating || wasAnimating else { return false }
        if renderer.present(frame.scene, viewport: frame.viewport, at: time, on: layer) {
            if wasAnimating, !isAnimating { onAnimationEnd() }
            wasAnimating = isAnimating
        } else {
            mailbox.withLock { $0.isNew = true }
        }
        return true
    }
}
