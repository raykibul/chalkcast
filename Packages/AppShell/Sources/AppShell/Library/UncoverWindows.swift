extension AnnotationCoordinator {
    /// Makes room for an ordinary window: in draw mode the overlay would catch its clicks, and a full-screen board hides
    /// it. Drawings and board pages are kept.
    func uncoverWindows() {
        if whiteboard.isFullScreen {
            setMode(.idle)
        } else if mode == .draw {
            setMode(.pointer)
        }
    }
}
