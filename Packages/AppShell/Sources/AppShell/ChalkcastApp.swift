import AppKit
import SwiftUI

public struct ChalkcastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    public init() {}

    public var body: some Scene {
        MenuBarExtra("Chalkcast", systemImage: "pencil.and.scribble") {
            Button("Quit Chalkcast") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let state = AppState()
}
