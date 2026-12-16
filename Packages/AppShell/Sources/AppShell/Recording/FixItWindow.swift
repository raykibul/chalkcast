import AppKit
import PlatformKit
import SwiftUI

/// Shows what keeps a recording from starting, with a way to fix each thing, and follows along as it gets fixed.
@MainActor
@Observable
final class FixItWindow {
    struct Actions {
        var check: () async -> [PreflightProblem]
        var request: (Permission) -> Void
        var openSettings: (Permission) -> Void
        var quitAndReopen: () -> Void
        /// Nil when the folder is fixed, as in the sandbox.
        var chooseFolder: (() -> Void)?
        var proceed: (_ withoutMicrophone: Bool) -> Void
    }

    /// Everything found when the window opened, in the same order, so that rows turn green instead of vanishing.
    private(set) var problems: [PreflightProblem] = []
    private(set) var open: [PreflightProblem] = []
    /// What the last button does, such as "Start Recording".
    private(set) var goal = ""

    @ObservationIgnored private(set) var panel: RecordingPanel?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private(set) var actions: Actions?
    @ObservationIgnored private let orderFront: @MainActor (NSWindow) -> Void

    init(orderFront: @escaping @MainActor (NSWindow) -> Void) { self.orderFront = orderFront }

    func show(_ problems: [PreflightProblem], goal: String, actions: Actions) {
        close()
        self.problems = problems
        self.goal = goal
        self.actions = actions
        open = problems
        let panel = RecordingPanel(.titled, title: "Before You Can Record", level: .floating)
        panel.setContent(FixItView(window: self, actions: actions))
        panel.onCancel = { [weak self] in self?.close() }
        panel.center()
        self.panel = panel
        orderFront(panel)
        if panel.isVisible { panel.makeKey() }
        watching = Task { [weak self] in
            // macOS does not tell when a permission or the free space changes.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                let current = await actions.check()
                guard !Task.isCancelled, let self else { return }
                update(to: current)
            }
        }
    }

    func update(to current: [PreflightProblem]) {
        guard current != open else { return }
        open = current
        problems = problems.map { old in current.first { $0.id == old.id } ?? old }
        problems += current.filter { new in !problems.contains { $0.id == new.id } }
        panel?.fitContent()
    }

    func close() {
        watching?.cancel()
        watching = nil
        actions = nil
        guard let panel else { return }
        self.panel = nil
        panel.close()
    }
}

struct FixItView: View {
    let window: FixItWindow
    let actions: FixItWindow.Actions

    private var onlyMicrophoneIsLeft: Bool { !window.open.isEmpty && window.open.allSatisfy(\.isAboutMicrophone) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(window.open.isEmpty ? "Everything is ready" : "Before you can record")
                    .font(.title2.bold())
                Text(
                    window.open.isEmpty
                        ? "You can start now."
                        : "Chalkcast needs your help with \(window.open.count == 1 ? "one thing" : "a few things")."
                )
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            VStack(spacing: 0) {
                ForEach(window.problems) { problem in
                    if problem != window.problems.first { Divider().padding(.leading, 52) }
                    FixItRow(problem: problem, isFixed: !window.open.contains(problem), actions: actions)
                }
            }
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
            HStack {
                Spacer()
                Button("Cancel") { window.close() }.keyboardShortcut(.cancelAction)
                if onlyMicrophoneIsLeft {
                    Button("Record Without Microphone") { actions.proceed(true) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(window.goal) { actions.proceed(false) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!window.open.isEmpty)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .padding(.top, 8)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FixItRow: View {
    let problem: PreflightProblem
    let isFixed: Bool
    let actions: FixItWindow.Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: isFixed ? "checkmark.circle.fill" : symbol)
                .font(.title2)
                .foregroundStyle(isFixed ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                .frame(width: 28)
                .accessibilityLabel(isFixed ? "Done" : "Needs attention")
            VStack(alignment: .leading, spacing: 4) {
                Text(isFixed ? fixedTitle : title).font(.headline)
                if !isFixed {
                    Text(explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack { buttons }.padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private var symbol: String {
        switch problem {
        case .screenRecording: "rectangle.dashed.badge.record"
        case .microphoneAccess, .noMicrophone: "mic.slash.fill"
        case .cameraAccess, .noCamera: "video.slash.fill"
        case .driveMissing: "externaldrive.badge.xmark"
        case .folderNotWritable: "folder.badge.questionmark"
        case .diskFull: "internaldrive"
        }
    }

    private var title: String {
        switch problem {
        case .screenRecording: "Screen recording is not allowed"
        case .microphoneAccess(let canAsk):
            canAsk ? "Chalkcast needs the microphone" : "The microphone is not allowed"
        case .noMicrophone: "No microphone is connected"
        case .cameraAccess(let canAsk): canAsk ? "Chalkcast needs the camera" : "The camera is not allowed"
        case .noCamera: "No camera is connected"
        case .driveMissing: "The drive for your recordings is not connected"
        case .folderNotWritable: "Chalkcast can’t save to your recordings folder"
        case .diskFull: "There is not enough free space"
        }
    }

    private var fixedTitle: String {
        switch problem {
        case .screenRecording: "Screen recording is allowed"
        case .microphoneAccess, .noMicrophone: "The microphone is ready"
        case .cameraAccess, .noCamera: "The camera is ready"
        case .driveMissing, .folderNotWritable, .diskFull: "Your recordings can be saved"
        }
    }

    private var explanation: String {
        switch problem {
        case .screenRecording:
            "In System Settings, under Privacy & Security > Screen & System Audio Recording, switch Chalkcast on. macOS may ask you to quit and reopen Chalkcast, and it asks again from time to time."
        case .microphoneAccess(true): "It records your voice with the lesson. macOS asks for your permission next."
        case .microphoneAccess(false):
            "To record your voice, switch Chalkcast on in System Settings, under Privacy & Security > Microphone."
        case .noMicrophone: "Connect one, or record the lesson without your voice."
        case .cameraAccess(true): "You chose to record the camera picture. macOS asks for your permission next."
        case .cameraAccess(false):
            "To record the camera picture, switch Chalkcast on in System Settings, under Privacy & Security > Camera."
        case .noCamera: "Connect one, or choose a screen or window to record."
        case .driveMissing: "Connect the drive, or save to another folder."
        case .folderNotWritable: "The folder may be locked or belong to someone else. Choose another one."
        case .diskFull(let free):
            "A recording needs at least 2 GB; \(free.formatted(.byteCount(style: .file))) are free. Empty the Trash, delete files you no longer need, or save to another drive."
        }
    }

    @ViewBuilder private var buttons: some View {
        switch problem {
        case .screenRecording:
            Button("Open System Settings") { actions.request(.screenRecording) }
            Button("Quit and Reopen", action: actions.quitAndReopen)
        case .microphoneAccess(true): Button("Allow Microphone…") { actions.request(.microphone) }
        case .microphoneAccess(false): Button("Open System Settings") { actions.openSettings(.microphone) }
        case .cameraAccess(true): Button("Allow Camera…") { actions.request(.camera) }
        case .cameraAccess(false): Button("Open System Settings") { actions.openSettings(.camera) }
        case .noMicrophone, .noCamera: EmptyView()
        case .driveMissing, .folderNotWritable, .diskFull:
            if let chooseFolder = actions.chooseFolder { Button("Choose Folder…", action: chooseFolder) }
        }
    }
}
