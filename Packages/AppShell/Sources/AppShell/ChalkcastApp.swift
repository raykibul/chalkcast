import AppKit
import SwiftUI

public struct ChalkcastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    public init() {}

    public var body: some Scene {
        MenuBarExtra("Chalkcast", systemImage: "pencil.and.scribble") {
            MenuContent(services: delegate.services)
        }
        Settings {
            SettingsView(services: delegate.services)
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
        Task { sender.reply(toApplicationShouldTerminate: await services.prepareToQuit()) }
        return .terminateLater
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
        Button("Quit Chalkcast") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
