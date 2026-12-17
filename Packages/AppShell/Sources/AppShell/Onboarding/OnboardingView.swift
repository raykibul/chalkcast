import PlatformKit
import SwiftUI

struct OnboardingView: View {
    @Bindable var onboarding: OnboardingController
    let services: AppServices

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch onboarding.step {
                case .welcome: welcome
                case .screenRecording: PermissionStep(onboarding: onboarding, explanation: .screenRecording)
                case .microphone: PermissionStep(onboarding: onboarding, explanation: .microphone)
                case .camera: PermissionStep(onboarding: onboarding, explanation: .camera)
                case .ready: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 44)
            .padding(.top, 36)
            footer.padding(20)
        }
        .frame(width: 540, height: 460)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            StepSymbol(name: "pencil.and.scribble", style: AnyShapeStyle(.tint))
            Text("Welcome to Chalkcast").font(.largeTitle.bold())
            Text("Draw on your screen, talk, and appear in a small camera bubble. Chalkcast records it all as a video.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
                fact("lock", "Your recordings stay on this Mac. There is no account.")
                fact("hand.raised", "macOS asks for your permission for the screen, microphone and camera.")
                fact("checklist", "You decide about each one in the next steps.")
            }
            .padding(.top, 8)
        }
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 22).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var ready: some View {
        VStack(spacing: 14) {
            let canRecord = services.permissions.status(for: .screenRecording) == .granted
            StepSymbol(
                name: canRecord ? "checkmark.circle.fill" : "exclamationmark.circle",
                style: canRecord ? AnyShapeStyle(.green) : AnyShapeStyle(.orange)
            )
            Text(canRecord ? "You’re ready" : "Almost ready").font(.largeTitle.bold())
            Text(
                canRecord
                    ? "Chalkcast lives in the menu bar at the top of your screen."
                    : "You can draw on the screen now. To record, allow screen recording; Chalkcast reminds you when you start."
            )
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                shortcut(.toggleRecording, "Start and stop a recording")
                shortcut(.toggleDraw, "Draw on the screen")
                shortcut(.toggleCamera, "Show your camera")
            }
            .padding(.top, 8)
            ForEach(HotkeyAction.allCases.filter { services.hotkeys.isUsedBySystem($0) }) { clash($0) }
        }
        .onAppear { services.hotkeys.refreshSystemShortcuts() }
    }

    /// Says that macOS has the same shortcut, and offers another one.
    @ViewBuilder private func clash(_ action: HotkeyAction) -> some View {
        let hotkeys = services.hotkeys
        if let keys = hotkeys.shortcutDescription(for: action), let other = hotkeys.alternativeDescription(for: action)
        {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(
                    action == .toggleDraw
                        ? "\(keys) also shows and hides the Dock on this Mac." : "macOS also uses \(keys) on this Mac."
                )
                .fixedSize(horizontal: false, vertical: true)
                Button("Use \(other) Instead") { hotkeys.useAlternative(for: action) }
            }
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.orange.opacity(0.1), in: .rect(cornerRadius: 8))
        }
    }

    @ViewBuilder private func shortcut(_ action: HotkeyAction, _ text: String) -> some View {
        if let keys = services.hotkeys.shortcutDescription(for: action) {
            GridRow {
                Text(keys)
                    .font(.body.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: .rect(cornerRadius: 6))
                Text(text)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var footer: some View {
        HStack {
            if onboarding.step != .welcome { Button("Back") { onboarding.back() } }
            Spacer()
            if onboarding.step == .ready {
                Button("Done") { onboarding.finish() }.keyboardShortcut(.defaultAction)
            } else {
                Button(nextTitle) { onboarding.next() }
                    .keyboardShortcut(isWaiting ? nil : .defaultAction)
            }
        }
        .controlSize(.large)
        .overlay {
            HStack(spacing: 7) {
                ForEach(OnboardingController.Step.allCases, id: \.self) { step in
                    Circle().fill(step == onboarding.step ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(
                "Step \(onboarding.step.rawValue + 1) of \(OnboardingController.Step.allCases.count)"
            )
        }
    }

    /// Whether this step's permission is still missing.
    private var isWaiting: Bool {
        onboarding.step.permission.map { services.permissions.status(for: $0) != .granted } ?? false
    }

    private var nextTitle: String { isWaiting ? "Not Now" : "Continue" }
}

private struct StepSymbol: View {
    let name: String
    let style: AnyShapeStyle

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 54))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(style)
            .frame(height: 70)
            .accessibilityHidden(true)
    }
}

/// Why one permission is needed.
struct PermissionExplanation {
    let permission: Permission
    let symbol: String
    let title: String
    let reason: String
    let privacy: String
    let button: String

    static let screenRecording = PermissionExplanation(
        permission: .screenRecording,
        symbol: "rectangle.inset.filled.badge.record",
        title: "Record your screen",
        reason: "Your lesson is what happens on your screen: slides, apps and your drawings.",
        privacy: "Chalkcast records only after you press record, and only what you choose.",
        button: "Allow Screen Recording…"
    )
    static let microphone = PermissionExplanation(
        permission: .microphone,
        symbol: "mic.fill",
        title: "Record your voice",
        reason: "Students hear you explain while you draw.",
        privacy:
            "The microphone is on only while you record, and while you choose what to record, to show its level. Without it, your lessons have no voice.",
        button: "Allow Microphone…"
    )
    static let camera = PermissionExplanation(
        permission: .camera,
        symbol: "person.crop.circle.fill",
        title: "Show yourself",
        reason: "You appear in a small bubble that you can place anywhere on the screen.",
        privacy: "The camera is on only while the bubble is visible. You can teach without it.",
        button: "Allow Camera…"
    )
}

private struct PermissionStep: View {
    let onboarding: OnboardingController
    let explanation: PermissionExplanation

    private var status: PermissionStatus { onboarding.permissions.status(for: explanation.permission) }
    private var isScreen: Bool { explanation.permission == .screenRecording }

    var body: some View {
        VStack(spacing: 12) {
            StepSymbol(name: explanation.symbol, style: AnyShapeStyle(.tint))
            Text(explanation.title).font(.title.bold())
            Text(explanation.reason).multilineTextAlignment(.center)
            Text(explanation.privacy)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            VStack(spacing: 12) {
                PermissionStatusLabel(status: status)
                switch status {
                case .granted: EmptyView()
                case .notDetermined:
                    Button(explanation.button) { ask() }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                case .denied:
                    Text(instructions)
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open System Settings") { ask() }.keyboardShortcut(.defaultAction)
                        if isScreen { Button("Quit and Reopen") { onboarding.quitAndReopen() } }
                    }
                    .controlSize(.large)
                }
            }
            .padding(.top, 10)
        }
    }

    private var instructions: String {
        switch explanation.permission {
        case .screenRecording:
            "Switch Chalkcast on under Privacy & Security > Screen & System Audio Recording. If it still says “Not allowed” here, quit and reopen Chalkcast."
        case .microphone: "Switch Chalkcast on under Privacy & Security > Microphone."
        case .camera: "Switch Chalkcast on under Privacy & Security > Camera."
        }
    }

    private func ask() { Task { await onboarding.ask(for: explanation.permission) } }
}

struct PermissionStatusLabel: View {
    let status: PermissionStatus

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.callout.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(color.opacity(0.12), in: .capsule)
    }

    private var text: String {
        switch status {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .notDetermined: "Not asked yet"
        }
    }

    private var symbol: String {
        switch status {
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .notDetermined: "circle.dashed"
        }
    }

    private var color: Color {
        switch status {
        case .granted: .green
        case .denied: .orange
        case .notDetermined: .secondary
        }
    }
}
