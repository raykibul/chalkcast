import PlatformKit
import SwiftUI

/// Recording section of the control bar.
struct RecordingControls: View {
    let services: AppServices

    private var recording: RecordingCoordinator { services.recording }

    var body: some View {
        switch services.state.recordingPhase {
        case .notRecording: idle
        case .preparing, .countdown: starting
        case .recording, .paused: running
        case .finalizing:
            ProgressView()
                .controlSize(.small)
                .frame(width: 28, height: 28)
                .accessibilityLabel("Saving the recording")
            Text("Saving…").font(.callout).foregroundStyle(.secondary).padding(.trailing, 4)
        }
    }

    @ViewBuilder private var idle: some View {
        ControlBarButton("Start recording", hint: hint(.toggleRecording)) {
            recording.toggle()
        } icon: {
            Image(systemName: "record.circle.fill").foregroundStyle(.red).font(.system(size: 18))
        }
        ScreenshotButton(recording: recording)
        ControlBarButton("Choose what to record", hint: recording.targets.summary) {
            recording.picker.show()
        } icon: {
            Image(systemName: recording.targets.symbol)
        }
    }

    @ViewBuilder private var starting: some View {
        ControlBarButton("Cancel recording", hint: hint(.toggleRecording)) {
            recording.cancelStart()
        } icon: {
            Image(systemName: "stop.circle").foregroundStyle(.red).font(.system(size: 18))
        }
        Text("Starting…").font(.callout).foregroundStyle(.secondary).padding(.trailing, 4)
    }

    @ViewBuilder private var running: some View {
        let isPaused = services.state.recordingPhase == .paused
        ControlBarButton("Stop and save", hint: hint(.toggleRecording)) {
            recording.stopRecording()
        } icon: {
            Image(systemName: "stop.circle.fill").foregroundStyle(.red).font(.system(size: 18))
        }
        ControlBarButton(isPaused ? "Resume" : "Pause", hint: hint(.togglePause)) {
            recording.togglePause()
        } icon: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
        }
        ScreenshotButton(recording: recording)
        RecordingTimer(
            seconds: recording.elapsedSeconds,
            limitMinutes: services.settings.timeLimitMinutes,
            isPaused: isPaused
        )
        if recording.recordsMicrophone, services.settings.recordsMicrophone {
            LevelMeter(model: recording.meter).frame(width: 44, height: 5).padding(.horizontal, 6)
        }
        if let problem = recording.problems.last {
            ControlBarButton(problem.notice.title, hint: "click for details") {
                recording.showProblems()
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        MoreButton(services: services)
    }

    private func hint(_ action: HotkeyAction) -> String? { services.hotkeys.shortcutDescription(for: action) }
}

/// Saves a picture of what a recording shows and puts it on the clipboard.
private struct ScreenshotButton: View {
    let recording: RecordingCoordinator

    var body: some View {
        ControlBarButton("Take screenshot", systemImage: "camera.viewfinder") { recording.takeScreenshot() }
    }
}

/// The rarely used commands. They have words because an icon for "discard" looks like the one that clears drawings.
private struct MoreButton: View {
    let services: AppServices
    @State private var isOpen = false

    var body: some View {
        ControlBarButton("More recording commands", systemImage: "ellipsis", isSelected: isOpen) { isOpen.toggle() }
            .controlBarPopup(isPresented: $isOpen) {
                RecordingCommands(recording: services.recording) { isOpen = false }
            }
    }
}

struct RecordingCommands: View {
    let recording: RecordingCoordinator
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            command("Start Over…", "arrow.counterclockwise") { recording.confirmRestart() }
            command("Discard Recording…", "trash") { recording.confirmDiscard() }
        }
    }

    private func command(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        ControlBarButton(title) {
            close()
            action()
        } icon: {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 20)
                Text(title).font(.system(size: 13, weight: .regular))
            }
            .padding(.horizontal, 8)
            .frame(width: 190, alignment: .leading)
        }
    }
}

struct RecordingTimer: View {
    let seconds: Int
    let limitMinutes: Int?
    let isPaused: Bool

    var body: some View {
        Text(Self.text(seconds))
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(isPaused ? .secondary : .primary)
            .frame(minWidth: 40)
            .padding(.horizontal, 4)
            .fixedSize()
            .help(
                limitMinutes.map { "Stops after \(RecordingCoordinator.spokenDuration($0 * 60))" } ?? "Recorded so far"
            )
            .accessibilityLabel(isPaused ? "Paused at" : "Recorded")
            .accessibilityValue(RecordingCoordinator.spokenDuration(seconds))
    }

    static func text(_ seconds: Int) -> String {
        let pattern: Duration.TimeFormatStyle.Pattern =
            seconds < 3600 ? .minuteSecond(padMinuteToLength: 2) : .hourMinuteSecond
        return Duration.seconds(seconds).formatted(.time(pattern: pattern))
    }
}
