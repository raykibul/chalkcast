import CaptureKit
import PlatformKit
import SwiftUI

struct RecordingMenuSection: View {
    let services: AppServices

    private var recording: RecordingCoordinator { services.recording }

    var body: some View {
        switch services.state.recordingPhase {
        case .notRecording: idle
        case .preparing, .countdown:
            Button("Cancel Recording") { recording.cancelStart() }
                .keyboardShortcut(services.hotkeys.menuShortcut(for: .toggleRecording))
        case .recording, .paused: running
        case .finalizing: Text("Saving the Recording…")
        }
    }

    @ViewBuilder private var idle: some View {
        @Bindable var settings = services.settings
        Button("Start Recording") { recording.startRecording() }
            .keyboardShortcut(services.hotkeys.menuShortcut(for: .toggleRecording))
        Button("Record: \(recording.targets.summary)…") { recording.picker.show() }
        Menu("Sound") {
            MicrophonePicker(services: services, recording: recording).pickerStyle(.inline)
            Divider()
            Toggle("Record the Mac’s Sound", isOn: $settings.recordsSystemAudio)
            Button("Microphone Mode: \(recording.microphoneMode.title)…") { MicrophoneDevices.showModePicker() }
        }
        Button("Take Screenshot") { recording.takeScreenshot() }
        if services.permissions.status(for: .screenRecording) != .granted {
            Button("Set Up Chalkcast…") { services.onboarding.show() }
        }
    }

    @ViewBuilder private var running: some View {
        let isPaused = services.state.recordingPhase == .paused
        Button("Stop and Save") { recording.stopRecording() }
            .keyboardShortcut(services.hotkeys.menuShortcut(for: .toggleRecording))
        Button(isPaused ? "Continue Recording" : "Pause") { recording.togglePause() }
            .keyboardShortcut(services.hotkeys.menuShortcut(for: .togglePause))
        Button("Take Screenshot") { recording.takeScreenshot() }
        Divider()
        Button("Start Over…") { recording.confirmRestart() }
        Button("Discard Recording…") { recording.confirmDiscard() }
    }
}

/// Shows at a glance whether a recording is running.
struct MenuBarIcon: View {
    let services: AppServices

    var body: some View {
        Image(systemName: Self.symbol(for: services.state.recordingPhase))
            .accessibilityLabel(Self.label(for: services.state.recordingPhase))
    }

    static func symbol(for phase: RecordingPhase) -> String {
        switch phase {
        case .notRecording: "pencil.and.scribble"
        case .preparing, .countdown, .finalizing: "circle.dotted"
        case .recording: "record.circle.fill"
        case .paused: "pause.circle.fill"
        }
    }

    static func label(for phase: RecordingPhase) -> String {
        switch phase {
        case .notRecording: "Chalkcast"
        case .preparing, .countdown: "Chalkcast, starting a recording"
        case .recording: "Chalkcast, recording"
        case .paused: "Chalkcast, recording paused"
        case .finalizing: "Chalkcast, saving the recording"
        }
    }
}

extension HotkeyManager {
    /// The global shortcut as a menu shows it.
    func menuShortcut(for action: HotkeyAction) -> KeyboardShortcut? {
        shortcutDescription(for: action).flatMap(KeyboardShortcut.init(glyphs:))
    }
}

extension KeyboardShortcut {
    /// Reads text such as "⌥⌘R". Nil for function keys and others that take more than one character.
    init?(glyphs: String) {
        var modifiers: EventModifiers = []
        var key = glyphs[...]
        while let first = key.first, key.count > 1 {
            switch first {
            case "⌃": modifiers.insert(.control)
            case "⌥": modifiers.insert(.option)
            case "⇧": modifiers.insert(.shift)
            case "⌘": modifiers.insert(.command)
            default: return nil
            }
            key = key.dropFirst()
        }
        guard let character = key.lowercased().first, !character.isWhitespace else { return nil }
        self.init(KeyEquivalent(character), modifiers: modifiers)
    }
}
