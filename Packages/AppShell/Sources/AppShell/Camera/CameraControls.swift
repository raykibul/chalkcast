import AppKit
import CameraKit
import PlatformKit
import SwiftUI

/// Camera section of the control bar: shows or hides the bubble, with the common choices in a popover.
struct CameraControls: View {
    let services: AppServices
    @State private var showsOptions = false

    private var camera: CameraCoordinator { services.camera }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: camera.toggle) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(camera.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .frame(width: 26, height: 26)
                    .contentShape(.rect)
            }
            .help(tooltip)
            .accessibilityLabel("Camera bubble")
            .accessibilityValue(camera.statusDescription ?? (camera.isOn ? "Shown" : "Hidden"))
            Button {
                showsOptions.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 26)
                    .contentShape(.rect)
            }
            .help("Camera options")
            .accessibilityLabel("Camera options")
            .popover(isPresented: $showsOptions, arrowEdge: .bottom) {
                CameraOptions(services: services)
                    .excludedFromCapture(by: services.captureExclusions)
            }
        }
        .buttonStyle(.borderless)
    }

    private var icon: String {
        switch camera.status {
        case .disconnected, .noCamera, .failed: "person.crop.circle.badge.exclamationmark"
        default: camera.isOn ? "person.crop.circle.fill" : "person.crop.circle"
        }
    }

    private var tooltip: String {
        let title = camera.isOn ? "Hide camera" : "Show camera"
        return services.hotkeys.shortcutDescription(for: .toggleCamera).map { "\(title) (\($0))" } ?? title
    }
}

/// Content of the popover.
struct CameraOptions: View {
    let services: AppServices

    var body: some View {
        let settings = services.settings
        VStack(alignment: .leading, spacing: 14) {
            if let status = services.camera.statusDescription {
                Label(status, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            group("Background") {
                BackgroundModePicker(settings: settings).filledSegments()
                switch settings.backgroundMode {
                case .blur: BlurStrengthSlider(camera: services.camera, settings: settings).labelsHidden()
                case .replace: ReplacementPicker(camera: services.camera, settings: settings).labelsHidden()
                case .none, .remove: EmptyView()
                }
            }
            group("Shape") { BubbleShapePicker(settings: settings).filledSegments() }
            group("Size") { BubbleSizePicker(settings: settings).filledSegments() }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(16)
        .frame(width: 300)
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
