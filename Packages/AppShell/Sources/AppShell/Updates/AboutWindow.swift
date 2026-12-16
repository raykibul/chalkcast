import AppKit
import SwiftUI

@MainActor
final class AboutWindow {
    private(set) var window: NSWindow?
    private unowned let services: AppServices
    private var closeObserver: (any NSObjectProtocol)?

    init(services: AppServices) { self.services = services }

    func show() {
        services.annotation.uncoverWindows()
        let window = window ?? makeWindow()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: .init(x: 0, y: 0, width: 300, height: 300),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "About Chalkcast"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = .moveToActiveSpace
        let host = NSHostingView(
            rootView: AboutView(information: .main, updates: services.updates, exclusions: services.captureExclusions)
        )
        // The content starts below the close button by itself.
        host.safeAreaRegions = []
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        services.captureExclusions.add(window)
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.forgetWindow() }
        }
        self.window = window
        return window
    }

    private func forgetWindow() {
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = nil
        if let window { services.captureExclusions.remove(window) }
        window = nil
    }
}

private struct AboutView: View {
    let information: AppInformation
    let updates: UpdateCoordinator
    let exclusions: CaptureExclusions
    @State private var showsNotices = false

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)
            Text("Chalkcast")
                .font(.title.weight(.semibold))
                .padding(.top, 8)
            Text(information.version)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 2)
            Text("Draw, talk and record your lessons.\nEverything stays on this Mac.")
                .font(.callout)
                .multilineTextAlignment(.center)
                .fixedSize()
                .padding(.top, 14)
            VStack(spacing: 8) {
                if updates.isAvailable { CheckForUpdatesButton(updates: updates) }
                if !information.notices.isEmpty {
                    Button("Third-Party Notices") { showsNotices = true }
                        .help("Licenses of the open source software in Chalkcast")
                }
            }
            .padding(.top, 20)
        }
        .labelStyle(.titleOnly)
        .padding(.horizontal, 36)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .frame(width: 320)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showsNotices) {
            NoticesView(notices: information.notices).excludedFromCapture(by: exclusions)
        }
    }
}

private struct NoticesView: View {
    let notices: [AppInformation.Notice]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Chalkcast contains open source software, with thanks to its authors.")
                    ForEach(notices) { notice in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(notice.name)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                            Text(notice.text)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .onExitCommand { dismiss() }
    }
}
