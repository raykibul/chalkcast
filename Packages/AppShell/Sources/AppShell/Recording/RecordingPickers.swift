import CaptureKit
import PlatformKit
import SwiftUI

/// No microphone, the system's choice, or a particular device.
enum MicrophoneChoice: Hashable {
    case none
    case automatic
    case device(String)
}

extension SettingsStore {
    var microphoneChoice: MicrophoneChoice {
        get { recordsMicrophone ? microphoneID.map(MicrophoneChoice.device) ?? .automatic : .none }
        set {
            recordsMicrophone = newValue != .none
            switch newValue {
            case .none: break
            case .automatic: microphoneID = nil
            case .device(let id): microphoneID = id
            }
        }
    }
}

struct MicrophonePicker: View {
    let services: AppServices
    let recording: RecordingCoordinator

    var body: some View {
        @Bindable var settings = services.settings
        Picker(selection: $settings.microphoneChoice) {
            Label("No Microphone", systemImage: "mic.slash").tag(MicrophoneChoice.none)
            Label("System Default", systemImage: "mic").tag(MicrophoneChoice.automatic)
            if !recording.microphones.isEmpty || missingID != nil { Divider() }
            ForEach(recording.microphones) { device in
                Label(device.name, systemImage: "mic").tag(MicrophoneChoice.device(device.id))
            }
            if let missingID {
                Label("Disconnected Microphone", systemImage: "mic.badge.xmark").tag(MicrophoneChoice.device(missingID))
            }
        } label: {
            Text("Microphone")
        }
        .help("Microphone")
    }

    /// The chosen device is not connected. It stays chosen and is used again when it returns.
    private var missingID: String? {
        guard let id = services.settings.microphoneID, !recording.microphones.contains(where: { $0.id == id }) else {
            return nil
        }
        return id
    }
}

extension QualityPreset {
    var title: String {
        switch self {
        case .small: "720p"
        case .standard: "1080p"
        case .smooth: "1080p, 60 fps"
        case .native: "Full Resolution"
        }
    }

    /// Rough file size of an hour with voice.
    func bytesPerHour(codec: VideoCodec) -> Int64 { Int64(bitrate(for: codec) + 128_000) / 8 * 3600 }
}

struct QualityPicker: View {
    let settings: SettingsStore

    var body: some View {
        Picker("Quality", selection: selection) {
            ForEach(QualityPreset.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .help("Quality: \(Self.sizeEstimate(settings))")
    }

    private var selection: Binding<QualityPreset> {
        Binding {
            settings.value(\.qualityPreset, default: .standard)
        } set: {
            settings.qualityPreset = $0.rawValue
        }
    }

    static func sizeEstimate(_ settings: SettingsStore) -> String {
        let preset = settings.value(\.qualityPreset, default: QualityPreset.standard)
        let bytes = preset.bytesPerHour(codec: settings.value(\.videoCodec, default: .hevc))
        let gigabytes = (Double(bytes) / 1e9).formatted(.number.precision(.fractionLength(0...1)))
        return "about \(gigabytes) GB per hour"
    }
}
