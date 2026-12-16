import Foundation

/// Launch options that keep test runs of the real app away from the user's data.
///
/// `--sandbox <folder>` puts settings, library, thumbnails and databases under `<folder>`.
struct LaunchConfiguration {
    /// Nil in normal use.
    let sandboxFolder: URL?
    let defaults: UserDefaults

    init(arguments: [String] = CommandLine.arguments) {
        if let index = arguments.firstIndex(of: "--sandbox"), index + 1 < arguments.count {
            let folder = URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
            sandboxFolder = folder
            // A path as suite name stores the plist at that path instead of in ~/Library/Preferences.
            defaults = UserDefaults(suiteName: folder.appending(path: "settings").path) ?? .standard
        } else {
            sandboxFolder = nil
            defaults = .standard
        }
    }

    /// Databases and whiteboard pages.
    var applicationSupportFolder: URL {
        sandboxFolder?.appending(path: "Application Support")
            ?? .applicationSupportDirectory.appending(path: "Chalkcast")
    }

    var thumbnailFolder: URL {
        sandboxFolder?.appending(path: "thumbnails")
            ?? .cachesDirectory.appending(path: "com.raykibul.chalkcast/thumbnails")
    }

    /// Overrides `SettingsStore.libraryFolder` when set.
    var libraryFolder: URL? { sandboxFolder?.appending(path: "Library") }
}
