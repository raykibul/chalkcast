import AppKit
import QuartzCore

/// Shows camera frames in a circle or a rounded rectangle, scaled to fill.
///
/// The view never draws a border, shadow or background: with `BackgroundEffect.remove` only the person is visible. Put it
/// in a window with `isOpaque = false`, `backgroundColor = .clear` and `hasShadow = false`, and use `BubbleGeometry` for
/// the window frame. Mirroring is `CameraPipeline.isMirrored`, so that recordings match and replacement backgrounds stay
/// readable.
public final class CameraBubbleView: NSView {
    /// Nil only on a Mac without Metal; the bubble is empty then.
    let renderer: BubbleRenderer?
    private weak var pipeline: CameraPipeline?
    private var consumer: CameraPipeline.ConsumerID?

    /// In a view that is not square, a circle is centered and as large as fits.
    public var shape: BubbleShape = .circle {
        didSet { updateLayout() }
    }

    public override init(frame: NSRect) {
        renderer = BubbleRenderer()
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        updateLayout()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit { disconnect() }

    public override func makeBackingLayer() -> CALayer { renderer?.layer ?? CALayer() }

    public override var isOpaque: Bool { false }

    // MARK: Frames

    /// Shows the frames of a pipeline from now on, replacing an earlier connection.
    ///
    /// The view cannot tell that its window is hidden: frames are processed and drawn as before. When hiding the bubble,
    /// call `CameraPipeline.stop`, which also turns the camera's light off, or `disconnect` to keep the camera ready; a
    /// pipeline without consumers does no work per frame.
    public func connect(to pipeline: CameraPipeline) {
        disconnect()
        self.pipeline = pipeline
        consumer = pipeline.addConsumer { [weak renderer] frame in renderer?.show(frame.pixelBuffer) }
    }

    /// Stops following the pipeline. The last frame stays until `clear`.
    public func disconnect() {
        if let consumer { pipeline?.removeConsumer(consumer) }
        consumer = nil
        pipeline = nil
    }

    /// Shows a single frame, for use without a pipeline. Can be called from any thread.
    public nonisolated func display(_ frame: CameraFrame) { renderer?.show(frame.pixelBuffer) }

    /// Makes the bubble empty, for example after `CameraSourceEvent.disconnected`, so no frozen picture is left.
    public nonisolated func clear() { renderer?.show(nil) }

    /// Whether the picture shows something at `point` (in this view's coordinates): false outside the shape, where a
    /// removed background is transparent, and while the bubble is empty.
    ///
    /// The window server does not look at the transparency of a Metal layer: the whole window catches clicks, also where
    /// nothing is drawn. Use this to set `NSWindow.ignoresMouseEvents` while the pointer moves.
    public func isVisible(at point: CGPoint) -> Bool {
        guard bounds.contains(point), let renderer else { return false }
        let scale = renderer.layer.contentsScale
        return renderer.isVisible(at: CGPoint(x: point.x * scale, y: (bounds.height - point.y) * scale))
    }

    // MARK: Size

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateLayout()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayout()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLayout()
        renderer?.setVisible(window != nil)
    }

    private func updateLayout() {
        guard let renderer else { return }
        let scale = window?.backingScaleFactor ?? 2
        renderer.layer.contentsScale = scale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        renderer.setLayout(.init(size: size, shape: shape))
    }
}
