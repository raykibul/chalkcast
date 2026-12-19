import AppKit
import PlatformKit
import SwiftUI

struct GeneralSettingsPane: View {
    let services: AppServices

    var body: some View {
        @Bindable var settings = services.settings
        Form {
            Section {
                LaunchAtLoginToggle(isAvailable: services.configuration.sandboxFolder == nil)
                Toggle("Show in Dock", isOn: $settings.showsInDock)
                Toggle("Show control bar", isOn: $settings.showsControlBar)
            }
            if services.updates.isAvailable { Section { AutomaticUpdatesToggle(updates: services.updates) } }
            Section("Recordings") {
                LibraryFolderRow(services: services)
                Toggle(isOn: $settings.copiesNewRecordings) {
                    Text("Copy new recordings to the clipboard")
                    Text("When a recording is saved, paste it straight into a chat, an email or a folder.")
                }
            }
            Section {
                LabeledContent {
                    CopyDiagnosticsButton()
                } label: {
                    Text("Diagnostics")
                    Text("App version and recent log messages, without names or content of lessons")
                }
            }
        }
    }
}

private struct LaunchAtLoginToggle: View {
    /// A test run must not register itself as a login item.
    let isAvailable: Bool
    @State private var status = LaunchAtLogin.Status.disabled
    @State private var hasFailed = false

    var body: some View {
        Toggle(isOn: isEnabled) {
            Text("Open at login")
            if hasFailed { Text("macOS did not allow the change").foregroundStyle(.red) }
            if status == .requiresApproval {
                Text("Waiting for you to allow it in System Settings > General > Login Items")
            }
        }
        .disabled(!isAvailable)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        if status == .requiresApproval {
            Button("Open Login Items Settings…") { LaunchAtLogin.openSystemSettings() }
        }
    }

    private var isEnabled: Binding<Bool> {
        Binding {
            status != .disabled
        } set: { isOn in
            do {
                try LaunchAtLogin.setEnabled(isOn)
                hasFailed = false
            } catch {
                hasFailed = true
            }
            refresh()
        }
    }

    private func refresh() {
        if isAvailable { status = LaunchAtLogin.status }
    }
}

private struct LibraryFolderRow: View {
    let services: AppServices
    @State private var problem: String?

    var body: some View {
        let folder = services.configuration.libraryFolder ?? services.settings.libraryFolder
        LabeledContent {
            Button("Choose…") {
                LibraryFolderPanel.show(services, on: NSApp.keyWindow) { isWritable in
                    problem = isWritable ? nil : "Chalkcast cannot save files in that folder"
                }
            }
            // A test run always uses its own folder.
            .disabled(services.configuration.libraryFolder != nil)
        } label: {
            Text("Recordings folder")
            Text((folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                .truncationMode(.middle)
                .lineLimit(1)
                .help(folder.path(percentEncoded: false))
            if let problem { Text(problem).foregroundStyle(.red) }
        }
    }
}

@MainActor
enum LibraryFolderPanel {
    /// Asks for a folder in a sheet. Without a window it is a panel of its own, which does not block the app either.
    static func show(_ services: AppServices, on window: NSWindow?, then: @escaping (_ isWritable: Bool) -> Void) {
        services.annotation.uncoverWindows()
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "New recordings are saved in this folder. Earlier ones stay where they are."
        panel.directoryURL = services.configuration.libraryFolder ?? services.settings.libraryFolder
        let finish = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let folder = panel.url else { return }
            let isWritable = FileManager.default.isWritableFile(atPath: folder.path(percentEncoded: false))
            if isWritable { services.settings.libraryFolder = folder }
            then(isWritable)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

private struct CopyDiagnosticsButton: View {
    private enum Phase { case ready, collecting, copied }
    @State private var phase = Phase.ready

    var body: some View {
        Button(phase == .copied ? "Copied" : "Copy Diagnostics") {
            phase = .collecting
            Task {
                let report = await Diagnostics.report()
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(report, forType: .string)
                phase = .copied
                try? await Task.sleep(for: .seconds(2))
                phase = .ready
            }
        }
        .disabled(phase != .ready)
    }
}
