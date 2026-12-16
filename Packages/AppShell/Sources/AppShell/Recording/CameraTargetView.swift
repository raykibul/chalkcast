import CameraKit
import PlatformKit
import SwiftUI

/// The camera in the target picker: the picture as it will be recorded, and which camera it comes from.
struct CameraTargetView: View {
    let picker: TargetPickerWindow
    let services: AppServices

    private var isChosen: Bool { picker.targets.choice == .camera }

    var body: some View {
        VStack(spacing: 12) {
            CameraPreview(services: services, isFullFrame: true)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    RoundedRectangle(cornerRadius: 13)
                        .strokeBorder(isChosen ? Color.accentColor : .clear, lineWidth: 3)
                        .padding(-5)
                }
                .frame(maxHeight: 176)
                .contentShape(.rect)
                .onTapGesture { picker.chooseCamera() }
                .help("Record the camera picture")
                .accessibilityAction(named: "Record Camera") { picker.chooseCamera() }
            CameraPicker(camera: services.camera, settings: services.settings)
                .labelsHidden()
                .frame(maxWidth: 260)
                .help("Camera")
            Text(note)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // There is only one thing to choose here.
        .onAppear { picker.chooseCamera() }
    }

    private var note: String {
        services.settings.recordsSystemAudio
            ? "You fill the video, and the bubble hides meanwhile. The sound of your Mac is not recorded."
            : "You fill the video, without the screen. The bubble hides meanwhile."
    }
}

extension CameraCoordinator {
    /// Whether a camera recording could start now.
    var canRecord: Bool {
        guard !needsAccess else { return false }
        switch status {
        case .off, .starting, .running: return true
        case .disconnected, .noCamera, .failed: return false
        }
    }
}
