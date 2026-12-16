import AppKit
import CameraKit
import SwiftUI

/// A short message in a corner of the bubble's display, such as "Camera disconnected". Fades by itself, lets clicks through and is not
/// recorded.
@MainActor
final class CameraNotice {
    struct Message: Equatable {
        var text: String
        var icon: String

        init(_ text: String, icon: String) {
            self.text = text
            self.icon = icon
        }
    }

    private(set) var message: Message?
    let panel: NSPanel
    private let orderFront: @MainActor (NSWindow) -> Void
    private var hiding: Task<Void, Never>?

    init(exclusions: CaptureExclusions, orderFront: @escaping @MainActor (NSWindow) -> Void) {
        self.orderFront = orderFront
        panel = NSPanel(
            contentRect: .init(x: 0, y: 0, width: 300, height: 60),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.level = .cameraBubble
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Registered before it is ever visible, so a recording never shows it for a moment.
        exclusions.add(panel)
    }

    isolated deinit {
        hiding?.cancel()
        panel.close()
    }

    func show(_ message: Message, on display: BubbleDisplay?) {
        self.message = message
        hiding?.cancel()
        let content = NSHostingView(rootView: CameraNoticeView(message: message))
        panel.setContentSize(content.fittingSize)
        panel.contentView = content
        if let display {
            let frame = BubbleGeometry(shape: .roundedRect)
                .frame(size: panel.frame.size, in: .bottomRight, of: display.screen)
            panel.setFrameOrigin(frame.origin)
        }
        panel.alphaValue = 1
        orderFront(panel)
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message.text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        hiding?.cancel()
        message = nil
        panel.orderOut(nil)
    }
}

struct CameraNoticeView: View {
    let message: CameraNotice.Message

    var body: some View {
        Label {
            Text(message.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: message.icon).foregroundStyle(.secondary).imageScale(.large)
        }
        .font(.callout)
        .frame(maxWidth: 260, alignment: .leading)
        .fixedSize()
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
    }
}
