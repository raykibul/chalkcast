import AppKit
import SwiftUI

public struct ChalkcastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    public init() {}

    public var body: some Scene {
        MenuBarExtra {
            MenuContent(services: delegate.services)
        } label: {
            MenuBarIcon(services: delegate.services)
        }
        Settings {
            SettingsView(services: delegate.services)
                .excludedFromCapture(by: delegate.services.captureExclusions)
        }
        .commands {
            // The standard item calls `NSApp.terminate` directly.
            CommandGroup(replacing: .appTermination) { QuitButton(services: delegate.services) }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let services = AppServices()

    func applicationDidFinishLaunching(_ notification: Notification) {
        services.start()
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
        SettingsLink { Text("Settings…") }
            .keyboardShortcut(",")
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
