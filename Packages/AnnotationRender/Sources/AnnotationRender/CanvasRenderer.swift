import CoreGraphics
import Foundation
import QuartzCore

/// Draws scenes in two steps: the committed figures into an offscreen image that is kept until they change, then
/// that image plus the live content for every frame.
///
/// Renderers are not thread-safe. `CanvasLayerView` uses its renderer on one render thread only.
public protocol CanvasRenderer: AnyObject {
    /// How often the committed content was drawn. For tests and measurements.
    var committedRedrawCount: Int { get }

    /// A layer that `present` can draw to.
    func makeLayer() -> CALayer

    /// Shows a frame. Returns false if the layer was not ready; the caller should try again later.
    func present(_ scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval, on layer: CALayer) -> Bool

    /// Draws a frame into a new sRGB image. `time` decides how far laser and fade pen strokes have faded.
    func image(of scene: CanvasScene, viewport: CanvasViewport, at time: TimeInterval) -> CGImage?
}
