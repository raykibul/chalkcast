import AppKit
import CameraKit
import PlatformKit
import SwiftUI

/// Camera section of the control bar: shows or hides the bubble, with the common choices in a popup.
struct CameraControls: View {
    let services: AppServices
    @State private var showsOptions = false

    var body: some View {
        let camera = services.camera
        ControlBarButton(
            camera.isOn ? "Hide camera" : "Show camera",
            systemImage: icon,
            hint: camera.isFullFrame
                ? "not while the camera fills the video"
                : services.hotkeys.shortcutDescription(for: .toggleCamera),
            isSelected: camera.isOn && !camera.isFullFrame,
            action: camera.toggle
        )
        .disabled(camera.isFullFrame)
        .accessibilityValue(camera.statusDescription ?? "")
        ControlBarButton("Camera options", isSelected: showsOptions) {
            showsOptions.toggle()
        } icon: {
            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
        }
        .controlBarPopup(isPresented: $showsOptions) {
            CameraOptions(services: services)
        }
    }

    private var icon: String {
        switch services.camera.status {
        case .disconnected, .noCamera, .failed: "person.crop.circle.badge.exclamationmark"
        default: "person.crop.circle"
        }
    }
}

/// Content of the popup.
struct CameraOptions: View {
    let services: AppServices

    var body: some View {
        let settings = services.settings
        VStack(alignment: .leading, spacing: 14) {
            if let status = services.camera.statusDescription {
                Label(status, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            if services.camera.offersPhoneOptions { TurnPhoneButton(settings: settings) }
            group("Background") {
                BackgroundModePicker(settings: settings).filledSegments()
                switch settings.backgroundMode {
                case .blur: BlurStrengthSlider(camera: services.camera, settings: settings).labelsHidden()
                case .replace: ReplacementPicker(camera: services.camera, settings: settings).labelsHidden()
                case .none, .remove: EmptyView()
                }
            }
            if settings.backgroundMode == .remove {
                group("Outline Around You") {
                    OutlinePicker(settings: settings).filledSegments()
                    if settings.outlineChoice != nil { OutlineColorPicker(settings: settings) }
                }
            }
            group("Shape") { BubbleShapePicker(settings: settings).filledSegments() }
            group("Size") { BubbleSizePicker(settings: settings).filledSegments() }
            HStack {
                Text("High Quality").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer()
                HighQualityToggle(settings: settings).toggleStyle(.switch).controlSize(.small)
            }
            .help("A sharper picture and finer edges around your hair. Uses more power.")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(4)
        .frame(width: 276)
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            content()
        }
    }
}

extension View {
    /// Segmented controls as wide as their container, where the system can do that.
    @ViewBuilder fileprivate func filledSegments() -> some View {
        if #available(macOS 26, *) { buttonSizing(.flexible) } else { self }
    }
}

extension CameraCoordinator {
    /// What is wrong, if anything.
    var statusDescription: String? {
        switch status {
        case .off, .starting, .running: nil
        case .disconnected: "Waiting for the camera to be reconnected"
        case .noCamera: "No camera connected"
        case .failed: "The camera stopped working"
        }
    }
}
