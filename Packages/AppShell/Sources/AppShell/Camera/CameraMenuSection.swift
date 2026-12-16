import CameraKit
import PlatformKit
import SwiftUI

struct CameraMenuSection: View {
    let services: AppServices

    private var camera: CameraCoordinator { services.camera }

    var body: some View {
        if let status = camera.statusDescription { Text(status) }
        Button(camera.isOn ? "Hide Camera" : "Show Camera", systemImage: "person.crop.circle", action: camera.toggle)
            .keyboardShortcut(services.hotkeys.menuShortcut(for: .toggleCamera))
        Menu("Camera Options", systemImage: "slider.horizontal.3") {
            CameraPicker(camera: camera, settings: services.settings)
            MirrorToggle(settings: services.settings)
            Divider()
            BackgroundModePicker(settings: services.settings)
            BubbleShapePicker(settings: services.settings)
            BubbleSizePicker(settings: services.settings)
            Menu("Move To") {
                ForEach(BubbleCorner.allCases, id: \.self) { corner in
                    Button(corner.title) { camera.bubble.move(to: corner) }
                }
            }
            .disabled(!camera.isOn)
        }
    }
}

struct CameraPicker: View {
    let camera: CameraCoordinator
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Camera", selection: $settings.cameraID) {
            Text("Automatic").tag(String?.none)
            Divider()
            ForEach(camera.cameras) { device in
                Label(device.name, systemImage: device.kind.icon).tag(Optional(device.id))
            }
            if let id = settings.cameraID, !camera.cameras.contains(where: { $0.id == id }) {
                Text("Not Connected").tag(Optional(id))
            }
        }
    }
}

struct MirrorToggle: View {
    @Bindable var settings: SettingsStore

    var body: some View { Toggle("Mirror Picture", isOn: $settings.mirrorsCamera) }
}

extension CameraDevice.Kind {
    var icon: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .external: "web.camera"
        case .continuity: "iphone"
        }
    }
}

extension HotkeyManager {
    /// The global shortcut in the form a menu item shows, if it is a plain character with modifiers.
    func menuShortcut(for action: HotkeyAction) -> KeyboardShortcut? {
        guard let text = shortcutDescription(for: action), let key = text.last, key.isLetter || key.isNumber else {
            return nil
        }
        var modifiers: EventModifiers = []
        for symbol in text.dropLast() {
            switch symbol {
            case "⌃": modifiers.insert(.control)
            case "⌥": modifiers.insert(.option)
            case "⇧": modifiers.insert(.shift)
            case "⌘": modifiers.insert(.command)
            default: return nil
            }
        }
        return KeyboardShortcut(KeyEquivalent(Character(key.lowercased())), modifiers: modifiers)
    }
}
