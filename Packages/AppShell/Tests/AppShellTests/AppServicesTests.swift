import AppKit
import Testing

@testable import AppShell

@MainActor
@Suite struct AppServicesTests {
    @Test func sandboxKeepsEverythingInsideItsFolder() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let configuration = try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])

        #expect(configuration.defaults !== UserDefaults.standard)
        for url in [configuration.applicationSupportFolder, configuration.thumbnailFolder, configuration.libraryFolder]
        {
            #expect(url?.path.hasPrefix(folder.path) == true)
        }
        configuration.defaults.set("value", forKey: "probe")
        #expect(UserDefaults.standard.string(forKey: "probe") == nil)
        configuration.defaults.synchronize()
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "settings.plist").path))
        #expect(!configuration.usesRealScreen && !configuration.usesRealCameraAndMicrophone)
        configuration.defaults.removePersistentDomain(forName: folder.appending(path: "settings").path)
    }

    @Test func normalLaunchUsesTheStandardLocations() throws {
        let configuration = try LaunchConfiguration(arguments: ["Chalkcast"])
        #expect(configuration.defaults === UserDefaults.standard)
        #expect(configuration.libraryFolder == nil)
        #expect(configuration.usesRealScreen && configuration.usesRealCameraAndMicrophone)
    }

    @Test(arguments: [
        ["--sandbox"], ["--sandbox", "--real-screen"], ["--sandbox=/tmp/x"], ["--sandbx", "/tmp/x"], ["--real-screen"],
        ["--sandbox", "relative"], ["--self-test", "/tmp/x"], ["--sandbox", "/tmp/x", "--self-test"],
        ["--sandbox", "/tmp/x", "--self-test", "relative"],
    ])
    func mistypedOptionsAreRefused(arguments: [String]) {
        #expect(throws: LaunchConfiguration.InvalidArguments.self) {
            try LaunchConfiguration(arguments: ["Chalkcast"] + arguments)
        }
    }

    @Test func aWindowIsRecordedFromAddingToClosing() {
        let windows = RecordedWindows()
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let id = CGWindowID(window.windowNumber)
        windows.add(window)
        windows.add(window)
        #expect(windows.windowIDs == [id])
        window.orderOut(nil)
        #expect(windows.windowIDs == [id], "hidden windows come back")
        window.close()
        #expect(windows.windowIDs.isEmpty)
    }

    @Test func aRefusedQuitIsToldToFeaturesThatWereReady() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let services = AppServices(
            configuration: try LaunchConfiguration(arguments: ["Chalkcast", "--sandbox", folder.path])
        )
        let features = [Feature(isReady: true), Feature(isReady: false), Feature(isReady: true)]
        #expect(await !services.prepareToQuit(features))
        #expect(features.map(\.wasRefused) == [true, false, false])
    }

    private final class Feature: FeatureCoordinator {
        let isReady: Bool
        private(set) var wasRefused = false
        init(isReady: Bool) { self.isReady = isReady }
        func start() {}
        func stop() {}
        func prepareToQuit() async -> Bool { isReady }
        func quitWasRefused() { wasRefused = true }
    }
}
