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

    @Test func aWindowOpenedWhileRecordingStaysInvisibleUntilTheVideoHidesIt() async {
        let exclusions = CaptureExclusions()
        let window = NSWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.alphaValue = 0.8
        var isApplied = false
        exclusions.apply = { while !isApplied { try? await Task.sleep(for: .milliseconds(5)) } }
        exclusions.add(window)
        #expect(window.alphaValue == 0)
        exclusions.add(window)
        isApplied = true
        #expect(await eventually { abs(window.alphaValue - 0.8) < 0.01 })
    }
}
