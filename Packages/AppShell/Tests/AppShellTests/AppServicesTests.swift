import AppKit
import Testing

@testable import AppShell

@MainActor
@Suite struct AppServicesTests {
    @Test func sandboxKeepsEverythingInsideItsFolder() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let configuration = LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])

        #expect(configuration.defaults !== UserDefaults.standard)
        for url in [configuration.applicationSupportFolder, configuration.thumbnailFolder, configuration.libraryFolder]
        {
            #expect(url?.path.hasPrefix(folder.path) == true)
        }
        configuration.defaults.set("value", forKey: "probe")
        #expect(UserDefaults.standard.string(forKey: "probe") == nil)
        configuration.defaults.removePersistentDomain(forName: folder.appending(path: "settings").path)
    }

    @Test func normalLaunchUsesTheStandardLocations() {
        let configuration = LaunchConfiguration(arguments: ["Chalkcast"])
        #expect(configuration.defaults === UserDefaults.standard)
        #expect(configuration.libraryFolder == nil)
    }

    @Test func exclusionsFollowAddedAndRemovedWindows() {
        let exclusions = CaptureExclusions()
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 10, height: 10),
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        exclusions.add(window)
        #expect(exclusions.windowIDs == [CGWindowID(window.windowNumber)])
        exclusions.remove(window)
        #expect(exclusions.windowIDs.isEmpty)
        window.close()
    }
}
