import Foundation

/// Preferences stored in a throwaway folder. A plain suite name would leave a file in ~/Library/Preferences
/// for every test, even after its domain is removed.
final class TemporaryDefaults {
    let defaults: UserDefaults
    private let folder: URL

    init() {
        folder = FileManager.default.temporaryDirectory.appending(path: "chalkcast-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: folder.appending(path: "defaults").path)!
    }

    deinit { try? FileManager.default.removeItem(at: folder) }
}
