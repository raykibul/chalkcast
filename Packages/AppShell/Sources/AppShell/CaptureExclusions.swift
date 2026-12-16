import AppKit
import Observation
import SwiftUI

/// Chalkcast's own windows that must not appear in a recording: control bar, countdown, settings, library and so on.
/// The drawing overlay and the camera bubble are never registered, because viewers should see them (spec 3.2).
@MainActor
@Observable
final class CaptureExclusions {
    /// Window numbers as ScreenCaptureKit knows them. Changes while recording, so observe it.
    private(set) var windowIDs: Set<CGWindowID> = []

    @ObservationIgnored private var windows: [ObjectIdentifier: (window: NSWindow, id: CGWindowID)] = [:]

    /// Call once the window has a window number: with `defer: true` that is when it is first put on screen.
    func add(_ window: NSWindow) {
        guard window.windowNumber > 0 else {
            assertionFailure("Window has no number yet")
            return
        }
        windows[ObjectIdentifier(window)] = (window, CGWindowID(window.windowNumber))
        windowIDs = Set(windows.values.map(\.id))
    }

    /// Call when the window closes for good.
    func remove(_ window: NSWindow) {
        windows[ObjectIdentifier(window)] = nil
        windowIDs = Set(windows.values.map(\.id))
    }
}

extension View {
    /// Keeps the window that shows this view out of recordings while it is open. For SwiftUI scenes such as Settings.
    func excludedFromCapture(by exclusions: CaptureExclusions) -> some View {
        background(CaptureExclusionAnchor(exclusions: exclusions))
    }
}

private struct CaptureExclusionAnchor: NSViewRepresentable {
    let exclusions: CaptureExclusions

    func makeNSView(context: Context) -> AnchorView { AnchorView(exclusions: exclusions) }
    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        private let exclusions: CaptureExclusions
        private weak var registered: NSWindow?

        init(exclusions: CaptureExclusions) {
            self.exclusions = exclusions
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let registered, registered !== window { exclusions.remove(registered) }
            registered = window
            guard let window else { return }
            // A window may get its number only when it is shown, and a new one when it is shown again.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(register),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
            register()
        }

        @objc private func register() {
            if let window, window.windowNumber > 0 { exclusions.add(window) }
        }
    }
}
