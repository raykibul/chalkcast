import CoreGraphics
import CoreMedia
import CoreVideo
import Dispatch
import Synchronization

/// A stand-in camera for tests and the app's self-test. Needs no permission and no hardware.
///
/// Vision does not take the drawn figure for a person: with `.blur`, `.remove` and `.replace` it disappears like the
/// rest of the room. To see those effects at work, use `.image` with a photo of a person.
public final class SyntheticFrameSource: CameraFrameSource {
    public enum Content: Sendable {
        /// A drawn person, swaying from side to side in front of a wall.
        case figure
        /// The same wall with nobody in front of it.
        case emptyRoom
        /// A still picture, scaled to fill the frame.
        case image(CGImage)
    }

    private let content: Content
    private let width: Int
    private let height: Int
    private let framesPerSecond: Int
    private let timer = Mutex<(any DispatchSourceTimer)?>(nil)

    public init(content: Content = .figure, width: Int = 1280, height: Int = 720, framesPerSecond: Int = 30) {
        self.content = content
        self.width = max(width, 2)
        self.height = max(height, 2)
        self.framesPerSecond = max(framesPerSecond, 1)
    }

    public func start(
        on queue: DispatchQueue,
        onFrame: @escaping @Sendable (CameraFrame) -> Void,
        onEvent: @escaping @Sendable (CameraSourceEvent) -> Void
    ) throws {
        stop()
        // Still content is drawn once and sent again and again.
        let still: CameraFrame? =
            if case .figure = content { nil } else { makeFrame(index: 0, time: .zero) }
        let start = DispatchTime.now()
        let rate = UInt64(framesPerSecond)
        let newTimer = DispatchSource.makeTimerSource(queue: queue)
        // A timer source merges ticks that pass while the handler is busy, just like a camera discarding late frames.
        newTimer.schedule(deadline: start, repeating: .nanoseconds(Int(1_000_000_000 / rate)), leeway: .milliseconds(1))
        newTimer.setEventHandler { [self] in
            let elapsed = DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            if let still {
                onFrame(CameraFrame(pixelBuffer: still.pixelBuffer, time: time))
            } else if let frame = makeFrame(index: Int(elapsed * rate / 1_000_000_000), time: time) {
                onFrame(frame)
            }
        }
        timer.withLock { $0 = newTimer }
        newTimer.activate()
    }

    public func stop() {
        timer.withLock {
            $0?.cancel()
            $0 = nil
        }
    }

    /// Draws one frame. The same index always gives the same picture.
    public func makeFrame(index: Int, time: CMTime) -> CameraFrame? {
        guard let buffer = PixelBuffers.make(width: width, height: height) else { return nil }
        PixelBuffers.draw(into: buffer) { context, bounds in
            switch content {
            case .image(let image):
                context.interpolationQuality = .high
                let size = CGSize(width: image.width, height: image.height)
                context.draw(image, in: PixelBuffers.aspectFill(size, in: bounds))
            case .emptyRoom:
                Self.drawRoom(in: context, bounds)
            case .figure:
                Self.drawRoom(in: context, bounds)
                Self.drawPerson(in: context, bounds, seconds: Double(index) / Double(framesPerSecond))
            }
        }
        return CameraFrame(pixelBuffer: buffer, time: time)
    }

    private static func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    private static func drawRoom(in context: CGContext, _ bounds: CGRect) {
        context.setFillColor(color(0.45, 0.60, 0.66))
        context.fill(bounds)
        context.setFillColor(color(0.36, 0.50, 0.57))
        let stripe = bounds.width / 16
        for index in stride(from: 0, to: 16, by: 2) {
            context.fill(CGRect(x: CGFloat(index) * stripe, y: 0, width: stripe, height: bounds.height))
        }
        context.setFillColor(color(0.93, 0.91, 0.82))
        context.fill(
            CGRect(
                x: bounds.width * 0.06,
                y: bounds.height * 0.5,
                width: bounds.width * 0.18,
                height: bounds.height * 0.35
            )
        )
    }

    private static func drawPerson(in context: CGContext, _ bounds: CGRect, seconds: Double) {
        let unit = bounds.height
        context.saveGState()
        context.translateBy(x: bounds.midX + unit * 0.08 * CGFloat(sin(seconds * .pi / 2)), y: 0)
        context.scaleBy(x: unit, y: unit)
        // Shoulders and arms, neck, ears, head, hair, face.
        context.setFillColor(color(0.20, 0.28, 0.50))
        let body = CGMutablePath()
        body.move(to: CGPoint(x: -0.40, y: 0))
        body.addCurve(
            to: CGPoint(x: -0.10, y: 0.36),
            control1: CGPoint(x: -0.38, y: 0.28),
            control2: CGPoint(x: -0.26, y: 0.31)
        )
        body.addLine(to: CGPoint(x: 0.10, y: 0.36))
        body.addCurve(
            to: CGPoint(x: 0.40, y: 0),
            control1: CGPoint(x: 0.26, y: 0.31),
            control2: CGPoint(x: 0.38, y: 0.28)
        )
        context.addPath(body)
        context.fillPath()
        let skin = color(0.80, 0.60, 0.48)
        context.setFillColor(color(0.70, 0.50, 0.40))
        context.fill(CGRect(x: -0.07, y: 0.33, width: 0.14, height: 0.14))
        context.setFillColor(color(0.18, 0.12, 0.10))
        context.fillEllipse(in: CGRect(x: -0.165, y: 0.46, width: 0.33, height: 0.40))
        context.setFillColor(skin)
        context.fillEllipse(in: CGRect(x: -0.17, y: 0.56, width: 0.05, height: 0.09))
        context.fillEllipse(in: CGRect(x: 0.12, y: 0.56, width: 0.05, height: 0.09))
        context.fillEllipse(in: CGRect(x: -0.14, y: 0.42, width: 0.28, height: 0.37))
        context.setFillColor(color(0.12, 0.10, 0.10))
        for x in [-0.075, 0.035] {
            context.fillEllipse(in: CGRect(x: x, y: 0.61, width: 0.04, height: 0.022))
            context.fill(CGRect(x: x - 0.01, y: 0.655, width: 0.06, height: 0.010))
        }
        context.setFillColor(color(0.68, 0.46, 0.37))
        context.fillEllipse(in: CGRect(x: -0.018, y: 0.545, width: 0.036, height: 0.05))
        context.setFillColor(color(0.66, 0.28, 0.28))
        context.fillEllipse(in: CGRect(x: -0.05, y: 0.485, width: 0.10, height: 0.025))
        context.restoreGState()
    }
}
