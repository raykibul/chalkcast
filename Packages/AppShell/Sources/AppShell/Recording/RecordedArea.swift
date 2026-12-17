import AppKit
import CaptureKit

/// The part of the screen that viewers see while recording. Whatever belongs in the video stays inside it.
struct RecordedArea: Equatable {
    var displayUUID: String
    /// In AppKit coordinates.
    var frame: CGRect
    /// The part without menu bar and Dock.
    var visibleFrame: CGRect
    /// False for a window or a region.
    var isWholeDisplay: Bool
}

extension RecordedArea {
    /// Nil for the camera, which is nowhere on the screen.
    init?(_ target: ResolvedTarget) {
        guard target.capture != .camera else { return nil }
        displayUUID = target.display.uuid
        frame = target.area
        let visible = target.area.intersection(target.display.visibleFrame)
        visibleFrame = visible.isNull ? target.area : visible
        if case .display = target.capture { isWholeDisplay = true } else { isWholeDisplay = false }
    }
}
