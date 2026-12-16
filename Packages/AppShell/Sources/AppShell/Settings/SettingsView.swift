import SwiftUI

/// The settings window. Each feature supplies its own pane, a `Form`.
struct SettingsView: View {
    let services: AppServices

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { Self.pane(GeneralSettingsPane(services: services)) }
            Tab("Drawing", systemImage: "pencil") { Self.pane(DrawingSettingsPane(services: services)) }
            Tab("Recording", systemImage: "record.circle") { Self.pane(RecordingSettingsPane(services: services)) }
            Tab("Camera", systemImage: "person.crop.circle") { Self.pane(CameraSettingsPane(services: services)) }
            Tab("Shortcuts", systemImage: "keyboard") { Self.pane(ShortcutsSettingsPane(services: services)) }
        }
        .frame(width: 560)
        .excludedFromCapture(by: services.captureExclusions)
    }

    static func pane(_ content: some View) -> some View {
        content
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Opens the settings window in front of other apps, which `SettingsLink` does not do for a menu bar app.
struct SettingsButton: View {
    let services: AppServices
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button("Settings…") {
            // The overlay would catch every click on the window.
            if services.state.annotationMode == .draw { services.annotation.setMode(.pointer) }
            NSApp.activate()
            openSettings()
        }
        .keyboardShortcut(",")
    }
}
