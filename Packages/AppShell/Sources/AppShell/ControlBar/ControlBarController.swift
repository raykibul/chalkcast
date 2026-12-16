import AppKit
import SwiftUI

/// Owns the floating control bar panel (spec S2).
@MainActor
final class ControlBarController: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}
}

/// The bar's content. Each feature supplies its own section.
struct ControlBarView: View {
    let services: AppServices

    var body: some View {
        HStack(spacing: 12) {
            RecordingControls(services: services)
            AnnotationControls(services: services)
            CameraControls(services: services)
        }
    }
}
