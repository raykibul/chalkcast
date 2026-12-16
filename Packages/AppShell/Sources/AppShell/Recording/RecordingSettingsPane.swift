import CaptureKit
import PlatformKit
import SwiftUI

struct RecordingSettingsPane: View {
    let services: AppServices

    private var recording: RecordingCoordinator { services.recording }

    var body: some View {
        @Bindable var settings = services.settings
        Form {
            Section("Video") {
                LabeledContent {
                    QualityPicker(settings: settings).labelsHidden().fixedSize()
                } label: {
                    Text("Quality")
                    Text(QualityPicker.sizeEstimate(settings).capitalizedFirstLetter)
                }
                Toggle(isOn: usesH264) {
                    Text("Maximum compatibility")
                    Text("H.264 plays on very old devices too. Files are nearly twice as large.")
                }
                Toggle("Show the mouse pointer", isOn: $settings.showsCursor)
                Toggle(isOn: $settings.highlightsClicks) {
                    Text("Highlight mouse clicks")
                    Text("Draws a ring around each click. Not available when recording a single window.")
                }
            }
            Section("Sound") {
                MicrophonePicker(services: services, recording: recording)
                if settings.recordsMicrophone { MicrophoneModeRow(recording: recording) }
                Toggle(isOn: $settings.recordsSystemAudio) {
                    Text("Record the Mac’s sound")
                    Text("For videos and other sounds you play. Chalkcast’s own sounds are left out.")
                }
            }
            Section("Start and Stop") {
                Picker("Countdown", selection: $settings.countdown) {
                    ForEach(CountdownLength.allCases, id: \.self) { length in
                        Text(length == .off ? "None" : "\(length.rawValue) seconds").tag(length)
                    }
                }
                Picker("Stop automatically", selection: $settings.timeLimitMinutes) {
                    Text("Never").tag(Int?.none)
                    Divider()
                    ForEach(timeLimits, id: \.self) { minutes in
                        Text("After \(RecordingCoordinator.spokenDuration(minutes * 60))").tag(Optional(minutes))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { recording.refreshMicrophoneMode() }
    }

    /// Includes a limit set some other way.
    private var timeLimits: [Int] {
        Set([5, 10, 15, 20, 30, 45, 60, 90, 120]).union([services.settings.timeLimitMinutes].compactMap(\.self))
            .sorted()
    }

    private var usesH264: Binding<Bool> {
        Binding {
            services.settings.value(\.videoCodec, default: VideoCodec.hevc) == .h264
        } set: {
            services.settings.videoCodec = ($0 ? VideoCodec.h264 : .hevc).rawValue
        }
    }
}

/// Shows the microphone mode and leads to the system's own picker, the only place where it can be changed.
struct MicrophoneModeRow: View {
    let recording: RecordingCoordinator

    var body: some View {
        LabeledContent {
            HStack {
                Text(recording.microphoneMode.title).foregroundStyle(.secondary)
                Button("Change…") { MicrophoneDevices.showModePicker() }
            }
        } label: {
            Text("Microphone mode")
            Text("Voice Isolation removes background noise best. macOS lets you choose it while the microphone is on.")
        }
    }
}

extension String {
    fileprivate var capitalizedFirstLetter: String { prefix(1).uppercased() + dropFirst() }
}
