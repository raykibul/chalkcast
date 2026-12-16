import AppKit
import SwiftUI

/// A question with a few buttons. `NSAlert` would appear in the video and block the main thread while recording.
struct RecordingDialog {
    struct Button {
        enum Role { case normal, preferred, cancel, destructive }

        var title: String
        var role: Role = .normal
        var action: @MainActor () -> Void = {}
    }

    var symbol: String
    var title: String
    var message: String
    /// The last one is on the right.
    var buttons: [Button]
}

@MainActor
final class RecordingDialogPresenter {
    private(set) var dialog: RecordingDialog?
    let panel: RecordingPanel
    private let exclusions: CaptureExclusions
    private let orderFront: @MainActor (NSWindow) -> Void

    init(exclusions: CaptureExclusions, orderFront: @escaping @MainActor (NSWindow) -> Void) {
        self.exclusions = exclusions
        self.orderFront = orderFront
        panel = RecordingPanel(.floating, title: "Chalkcast")
        exclusions.add(panel)
        panel.onCancel = { [weak self] in self?.cancel() }
    }

    isolated deinit {
        panel.onCancel = {}
        panel.close()
    }

    func show(_ dialog: RecordingDialog, on display: RecordableDisplay?) {
        self.dialog = dialog
        panel.setContent(
            RecordingDialogView(dialog: dialog) { [weak self] button in
                self?.close()
                button.action()
            }
        )
        if let area = display?.visibleFrame ?? NSScreen.screens.first?.visibleFrame {
            panel.center(on: area, within: area)
        }
        orderFront(panel)
        exclusions.add(panel)
        if panel.isVisible { panel.makeKey() }
        Accessibility.announce("\(dialog.title) \(dialog.message)")
    }

    /// Runs the button with `title`, for the self-test.
    func press(_ title: String) {
        guard let button = dialog?.buttons.first(where: { $0.title == title }) else { return }
        close()
        button.action()
    }

    func close() {
        dialog = nil
        panel.orderOut(nil)
    }

    private func cancel() {
        guard let button = dialog?.buttons.first(where: { $0.role == .cancel }) else { return }
        close()
        button.action()
    }
}

struct RecordingDialogView: View {
    let dialog: RecordingDialog
    let press: (RecordingDialog.Button) -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: dialog.symbol)
                .font(.system(size: 34))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .frame(height: 42)
                .accessibilityHidden(true)
            Text(dialog.title).font(.headline).multilineTextAlignment(.center)
            Text(dialog.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(dialog.buttons, id: \.title) { button in
                    Button(role: button.role == .destructive ? .destructive : nil) {
                        press(button)
                    } label: {
                        Text(button.title).frame(maxWidth: .infinity)
                    }
                    .keyboardShortcut(shortcut(for: button.role))
                }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(20)
        .frame(width: dialog.buttons.count > 2 ? 400 : 320)
        .hudBackground()
        .padding(4)
    }

    private func shortcut(for role: RecordingDialog.Button.Role) -> KeyboardShortcut? {
        switch role {
        case .preferred: .defaultAction
        case .cancel: .cancelAction
        case .normal, .destructive: nil
        }
    }
}
