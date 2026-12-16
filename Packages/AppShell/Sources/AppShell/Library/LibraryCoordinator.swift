/// Library and review windows.
@MainActor
final class LibraryCoordinator: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}
}
