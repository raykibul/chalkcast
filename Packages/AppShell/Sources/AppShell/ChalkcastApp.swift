import AppKit
import SwiftUI

public struct ChalkcastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    public init() {}

    /// Runs the app. `makeUpdater` is only called if updates are set up.
    public static func main(makeUpdater: @escaping @MainActor () -> any AppUpdater) {
        self.makeUpdater = makeUpdater
        main()
    }

    static private(set) var makeUpdater: (@MainActor () -> any AppUpdater)?

    public var body: some Scene {
        MenuBarExtra {
            MenuContent(services: delegate.services)
        } label: {
            MenuBarIcon(services: delegate.services)
        }
        Settings {
            SettingsView(services: delegate.services)
        }
        .commands {
            CommandGroup(replacing: .appInfo) { AboutMenuSection(services: delegate.services) }
            // The standard item opens the window below the drawing overlay.
            CommandGroup(replacing: .appSettings) { SettingsButton(services: delegate.services) }
            // The standard item calls `NSApp.terminate` directly.
            CommandGroup(replacing: .appTermination) { QuitButton(services: delegate.services) }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let services = AppServices()

    func applicationDidFinishLaunching(_ notification: Notification) {
        observeChanges(of: services) { services in
            let policy: NSApplication.ActivationPolicy = services.settings.showsInDock ? .regular : .accessory
            guard NSApp.activationPolicy() != policy else { return }
            let wasActive = NSApp.isActive
            NSApp.setActivationPolicy(policy)
            // Leaving the Dock deactivates the app, which would hide the settings window behind others.
            if wasActive { NSApp.activate() }
        }
        services.start()
        LaunchTime.measure()
    }

    /// A click on the Dock icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        services.settings.showsControlBar = true
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        services.quitController.shouldTerminate { sender.reply(toApplicationShouldTerminate: $0) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        services.stop()
    }
}

/// The menu bar menu. Each feature supplies its own section.
struct MenuContent: View {
    let services: AppServices

    var body: some View {
        RecordingMenuSection(services: services)
        Divider()
        AnnotationMenuSection(services: services)
        Divider()
        CameraMenuSection(services: services)
        Divider()
        LibraryMenuSection(services: services)
        SettingsButton(services: services)
        Divider()
        AboutMenuSection(services: services)
        Divider()
        QuitButton(services: services)
    }
}

struct QuitButton: View {
    let services: AppServices

    var body: some View {
        Button("Quit Chalkcast") { services.quit() }
            .keyboardShortcut("q")
    }
}
