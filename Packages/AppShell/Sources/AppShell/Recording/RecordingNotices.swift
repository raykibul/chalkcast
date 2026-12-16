import AppKit
import SwiftUI

/// A message beside the recording, such as "Your microphone is silent". Never part of the video.
struct RecordingNotice: Identifiable {
    enum Tone { case information, success, warning }

    /// A new notice replaces the one with the same id.
    var id: String
    var tone: Tone
    var symbol: String
    var title: String
    var message: String
    var actionTitle: String?
    var action: () -> Void = {}
    /// Goes away by itself; warnings stay until their cause is gone or the teacher closes them.
    var isBrief: Bool { tone != .warning }
}

/// Stacks notices in the top right corner of the display being recorded.
@MainActor
final class RecordingNotices {
    private(set) var notices: [RecordingNotice] = []
    let panel: RecordingPanel
    private var expiry: [String: Task<Void, Never>] = [:]
    private let displays: @MainActor () -> [RecordableDisplay]
    private let orderFront: @MainActor (NSWindow) -> Void
    var lifetime = Duration.seconds(8)
    /// `RecordableDisplay.uuid` of the display that shows the notices. The main display takes over while it is gone.
    var displayUUID: String?

    init(
        displays: @escaping @MainActor () -> [RecordableDisplay],
        orderFront: @escaping @MainActor (NSWindow) -> Void
    ) {
        self.displays = displays
        self.orderFront = orderFront
        panel = RecordingPanel(.floating, title: "Chalkcast Notice")
    }

    isolated deinit {
        for task in expiry.values { task.cancel() }
        panel.close()
    }

    func post(_ notice: RecordingNotice) {
        remove(notice.id)
        notices.append(notice)
        Accessibility.announce("\(notice.title). \(notice.message)")
        if notice.isBrief {
            expiry[notice.id] = Task { [weak self, lifetime] in
                try? await Task.sleep(for: lifetime)
                if !Task.isCancelled { self?.remove(notice.id) }
            }
        }
        update()
    }

    func remove(_ id: String) {
        expiry.removeValue(forKey: id)?.cancel()
        guard notices.contains(where: { $0.id == id }) else { return }
        notices.removeAll { $0.id == id }
        update()
    }

    func removeAll() { for notice in notices { remove(notice.id) } }

    /// Call this also when displays were connected or disconnected.
    func update() {
        guard !notices.isEmpty else { return panel.orderOut(nil) }
        panel.setContent(
            RecordingNoticeList(notices: notices) { [weak self] notice, isAction in
                self?.remove(notice.id)
                if isAction { notice.action() }
            }
        )
        let displays = displays()
        let display = displays.first { $0.uuid == displayUUID } ?? displays.first
        guard let area = display?.visibleFrame else { return }
        panel.setFrameOrigin(
            CGPoint(x: area.maxX - panel.frame.width - 8, y: area.maxY - panel.frame.height - 8)
        )
        orderFront(panel)
    }
}

struct RecordingNoticeList: View {
    let notices: [RecordingNotice]
    let close: (_ notice: RecordingNotice, _ runsAction: Bool) -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(notices) { notice in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: notice.symbol)
                        .font(.title3)
                        .foregroundStyle(color(of: notice))
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(notice.title).font(.headline)
                        Text(notice.message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let title = notice.actionTitle {
                            Button(title) { close(notice, true) }.padding(.top, 4)
                        }
                    }
                    Spacer(minLength: 0)
                    Button {
                        close(notice, false)
                    } label: {
                        Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                    .accessibilityLabel("Close notice")
                }
                .padding(12)
                .frame(width: 340)
                .hudBackground(cornerRadius: 14)
                .accessibilityElement(children: .contain)
            }
        }
        .padding(8)
    }

    private func color(of notice: RecordingNotice) -> Color {
        switch notice.tone {
        case .information: .accentColor
        case .success: .green
        case .warning: .orange
        }
    }
}
