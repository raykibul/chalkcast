import Foundation

/// Launch options that keep test runs of the real app away from the user's data and devices.
///
/// - `--sandbox <folder>` puts settings, library, thumbnails and databases under `<folder>`, registers no global
///   shortcuts, and replaces screen, camera and microphone with generated pictures and sound.
/// - `--real-screen`, together with `--sandbox`, records the real screen.
/// - `--self-test <folder>`, together with `--sandbox`, makes the app drive its own features, write pictures and
///   `report.json` to `<folder>`, and quit. The exit code is 0 only if every check passed.
struct LaunchConfiguration {
    struct InvalidArguments: Error { let message: String }

    /// Nil in normal use.
    let sandboxFolder: URL?
    let defaults: UserDefaults
    let usesRealScreen: Bool
    /// Set when the app should test itself; see `FeatureCoordinator.selfTest(_:)`.
    let selfTestFolder: URL?

    /// Always false in a sandbox.
    var usesRealCameraAndMicrophone: Bool { sandboxFolder == nil }

    /// Throws rather than falling back, so that a mistyped test run never works on the user's data.
    init(arguments: [String]) throws(InvalidArguments) {
        let ours = arguments.dropFirst().filter { $0.hasPrefix("--") }
        if let unknown = ours.first(where: { !["--sandbox", "--real-screen", "--self-test"].contains($0) }) {
            throw InvalidArguments(message: "Unknown option \(unknown)")
        }
        guard let index = arguments.firstIndex(of: "--sandbox") else {
            guard ours.isEmpty else { throw InvalidArguments(message: "\(ours[0]) needs --sandbox <folder>") }
            sandboxFolder = nil
            defaults = .standard
            usesRealScreen = true
            selfTestFolder = nil
            return
        }
        let folder = try Self.folder(after: index, in: arguments)
        selfTestFolder = try arguments.firstIndex(of: "--self-test").map { index throws(InvalidArguments) in
            try Self.folder(after: index, in: arguments)
        }
        // A path as suite name stores the plist at that path instead of in ~/Library/Preferences.
        guard let suite = UserDefaults(suiteName: folder.appending(path: "settings").path) else {
            throw InvalidArguments(message: "Cannot keep settings in the sandbox folder")
        }
        sandboxFolder = folder
        defaults = suite
        usesRealScreen = ours.contains("--real-screen")
    }

    private static func folder(after index: Int, in arguments: [String]) throws(InvalidArguments) -> URL {
        guard index + 1 < arguments.count, arguments[index + 1].hasPrefix("/") else {
            throw InvalidArguments(message: "\(arguments[index]) needs the absolute path of a folder")
        }
        return URL(filePath: arguments[index + 1], directoryHint: .isDirectory)
    }

    /// Quits with a message on standard error if the options make no sense.
    static func fromCommandLine() -> LaunchConfiguration {
        do {
            return try LaunchConfiguration(arguments: CommandLine.arguments)
        } catch {
            FileHandle.standardError.write(Data("Chalkcast: \(error.message)\n".utf8))
            exit(EX_USAGE)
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
