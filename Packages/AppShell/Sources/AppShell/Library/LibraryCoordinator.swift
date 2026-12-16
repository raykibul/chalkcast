import Foundation

/// Library and review windows.
@MainActor
final class LibraryCoordinator: FeatureCoordinator {
    private unowned let services: AppServices

    init(services: AppServices) { self.services = services }

    func start() {}
    func stop() {}

    /// Adds a new recording to the library and opens it for review.
    func recordingFinished(at url: URL) {}
}
