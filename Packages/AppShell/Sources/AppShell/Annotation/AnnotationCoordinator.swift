/// Overlay windows, drawing tools and whiteboard.
@MainActor
final class AnnotationCoordinator: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}
}
