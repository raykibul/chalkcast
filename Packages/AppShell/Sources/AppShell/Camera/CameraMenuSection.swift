import CameraKit
import PlatformKit
import SwiftUI

struct CameraMenuSection: View {
    let services: AppServices

    private var camera: CameraCoordinator { services.camera }

    var body: some View {
        if let status = camera.statusDescription { Text(status) }
        Button(camera.isOn ? "Hide Camera" : "Show Camera", systemImage: "person.crop.circle", action: camera.toggle)
            .keyboardShortcut(services.hotkeys.keyboardShortcut(for: .toggleCamera))
            .disabled(camera.isFullFrame)
        Menu("Camera Options", systemImage: "slider.horizontal.3") {
            CameraPicker(camera: camera, settings: services.settings)
            if camera.offersPhoneOptions { TurnPhoneButton(settings: services.settings) }
            MirrorToggle(settings: services.settings)
            HighQualityToggle(settings: services.settings)
            Divider()
            BackgroundModePicker(settings: services.settings)
            if services.settings.backgroundMode == .remove { OutlinePicker(settings: services.settings) }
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

/// The camera app of a phone does not turn with the phone, so a phone on its side shows the teacher lying down.
struct TurnPhoneButton: View {
    let settings: SettingsStore

    var body: some View {
        Button("Turn iPhone Picture", systemImage: "rotate.right") { settings.phoneQuarterTurns += 1 }
    }
}

struct MirrorToggle: View {
    @Bindable var settings: SettingsStore

    var body: some View { Toggle("Mirror Picture", isOn: $settings.mirrorsCamera) }
}

struct HighQualityToggle: View {
    @Bindable var settings: SettingsStore

    var body: some View { Toggle("High Quality", isOn: $settings.usesHighQualityCamera) }
}

extension CameraDevice.Kind {
    var icon: String {
        switch self {
        case .builtIn: "laptopcomputer"
        case .external: "web.camera"
        case .continuity, .phone: "iphone"
        }
    }
}
