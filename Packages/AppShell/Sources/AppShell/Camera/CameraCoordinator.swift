/// Camera pipeline and bubble window.
@MainActor
final class CameraCoordinator: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}
}
