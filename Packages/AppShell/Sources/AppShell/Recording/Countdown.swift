import AppKit
import CaptureKit
import Observation
import SwiftUI

/// The seconds before a recording starts.
@MainActor
@Observable
final class Countdown {
    private(set) var remaining = 0
    private(set) var isRunning = false
    @ObservationIgnored private var isSkipped = false
    @ObservationIgnored let panel: RecordingPanel
    @ObservationIgnored private let exclusions: CaptureExclusions
    @ObservationIgnored private let orderFront: @MainActor (NSWindow) -> Void
    @ObservationIgnored private let beat: Duration

    init(
        exclusions: CaptureExclusions,
        beat: Duration,
        orderFront: @escaping @MainActor (NSWindow) -> Void
    ) {
        self.exclusions = exclusions
        self.orderFront = orderFront
        self.beat = beat
        panel = RecordingPanel(.floating, title: "Countdown")
        exclusions.add(panel)
    }

    isolated deinit {
        panel.onCancel = {}
        panel.close()
    }

    /// Returns false when the task was cancelled.
    func run(
        seconds: Int,
        target: ResolvedTarget,
        meter: LevelMeterModel?,
        cancel: @escaping () -> Void
    ) async -> Bool {
        guard seconds > 0 else { return !Task.isCancelled }
        remaining = seconds
        isSkipped = false
        isRunning = true
        panel.onCancel = cancel
        panel.setContent(
            CountdownView(
                countdown: self,
                targetName: target.name,
                meter: meter,
                skip: { [weak self] in self?.skip() },
                cancel: cancel
            )
        )
        panel.center(on: target.area, within: target.display.visibleFrame)
        orderFront(panel)
        exclusions.add(panel)
        // Esc and Return work at once; the app in front stays active and gets the keyboard back afterwards.
        if panel.isVisible { panel.makeKey() }
        Accessibility.announce("Recording starts in \(seconds) seconds")
        defer {
            isRunning = false
            panel.onCancel = {}
            panel.orderOut(nil)
        }

        var next = ContinuousClock.now + beat
        while remaining > 0, !isSkipped {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
            if ContinuousClock.now >= next {
                next += beat
                remaining -= 1
            }
        }
        return !Task.isCancelled
    }

    func skip() { isSkipped = true }
}

struct CountdownView: View {
    let countdown: Countdown
    let targetName: String
    let meter: LevelMeterModel?
    let skip: () -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        VStack(spacing: 14) {
            Text("\(max(1, countdown.remaining))")
                .font(.system(size: 96, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(reducesMotion ? .identity : .numericText(countsDown: true))
                .animation(reducesMotion ? nil : .snappy, value: countdown.remaining)
                .frame(height: 100)
                .accessibilityLabel("Recording starts in \(countdown.remaining)")
            Label(targetName, systemImage: "record.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if let meter {
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                    LevelMeter(model: meter).frame(width: 140, height: 6)
                }
            }
            HStack(spacing: 8) {
                Button(action: cancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .keyboardShortcut(.cancelAction)
                Button(action: skip) { Text("Start Now").frame(maxWidth: .infinity) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 250)
        .hudBackground(cornerRadius: 24)
        .padding(4)
    }
}
