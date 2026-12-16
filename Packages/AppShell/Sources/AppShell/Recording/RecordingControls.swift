import PlatformKit
import SwiftUI

/// Recording section of the control bar. Uses no menus or popovers: those are windows of their own, which would appear
/// in the video before they could be hidden.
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
        BarButton("Start recording", hint: hint(.toggleRecording)) {
            recording.toggle()
        } icon: {
            Image(systemName: "record.circle.fill").foregroundStyle(.red).font(.system(size: 18))
        }
        BarButton("Choose what to record", hint: recording.targets.summary) {
            recording.picker.show()
        } icon: {
            Image(systemName: recording.targets.symbol)
        }
    }

    @ViewBuilder private var starting: some View {
        BarButton("Cancel recording", hint: hint(.toggleRecording)) {
            recording.cancelStart()
        } icon: {
            Image(systemName: "stop.circle").foregroundStyle(.red).font(.system(size: 18))
        }
        Text("Starting…").font(.callout).foregroundStyle(.secondary).padding(.trailing, 4)
    }

    @ViewBuilder private var running: some View {
        let isPaused = services.state.recordingPhase == .paused
        BarButton("Stop and save", hint: hint(.toggleRecording)) {
            recording.stopRecording()
        } icon: {
            Image(systemName: "stop.circle.fill").foregroundStyle(.red).font(.system(size: 18))
        }
        BarButton(isPaused ? "Continue recording" : "Pause", hint: hint(.togglePause)) {
            recording.togglePause()
        } icon: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
        }
        RecordingTimer(
            seconds: recording.elapsedSeconds,
            limitMinutes: services.settings.timeLimitMinutes,
            isPaused: isPaused
        )
        if recording.recordsMicrophone {
            LevelMeter(model: recording.meter).frame(width: 44, height: 5).padding(.horizontal, 6)
        }
        if let problem = recording.problems.last {
            BarButton(problem.notice.title, hint: "click for details") {
                recording.showProblems()
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        BarButton("Start over") {
            recording.confirmRestart()
        } icon: {
            Image(systemName: "arrow.counterclockwise")
        }
        BarButton("Discard recording") {
            recording.confirmDiscard()
        } icon: {
            Image(systemName: "trash")
        }
    }

    private func hint(_ action: HotkeyAction) -> String? { services.hotkeys.shortcutDescription(for: action) }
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

/// The title is the tooltip and the VoiceOver label.
private struct BarButton<Icon: View>: View {
    private let title: String
    private let hint: String?
    private let action: () -> Void
    private let icon: Icon
    @State private var isHovered = false

    init(_ title: String, hint: String? = nil, action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.hint = hint
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            icon
                .font(.system(size: 14, weight: .medium))
                .frame(minWidth: 28, minHeight: 28)
                .background(.primary.opacity(isHovered ? 0.08 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(hint.map { "\(title) (\($0))" } ?? title)
        .accessibilityLabel(title)
    }
}
