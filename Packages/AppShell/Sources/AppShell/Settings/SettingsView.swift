import SwiftUI

/// The settings window. Each feature supplies its own pane.
struct SettingsView: View {
    let services: AppServices

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettingsPane(services: services) }
            Tab("Drawing", systemImage: "pencil.tip") { DrawingSettingsPane(services: services) }
            Tab("Recording", systemImage: "record.circle") { RecordingSettingsPane(services: services) }
            Tab("Camera", systemImage: "person.crop.circle") { CameraSettingsPane(services: services) }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutsSettingsPane(services: services) }
        }
        .scenePadding()
        .frame(width: 560)
    }
}
