/// Recording flow from permission check to finished file.
@MainActor
final class RecordingCoordinator: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}
}
