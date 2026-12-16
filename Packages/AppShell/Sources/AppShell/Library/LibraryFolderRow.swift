import PlatformKit
import SwiftUI

/// Settings row for the folder where recordings are kept.
struct LibraryFolderRow: View {
    let services: AppServices

    private var folder: URL { services.configuration.libraryFolder ?? services.settings.libraryFolder }
    private var isFixed: Bool { services.configuration.libraryFolder != nil }

    var body: some View {
        LabeledContent("Recordings folder") {
            VStack(alignment: .leading, spacing: 6) {
                Text((folder.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path(percentEncoded: false))
                HStack {
                    Button("Choose…") { Task { await choose() } }
                        .disabled(isFixed)
                        .help(
                            isFixed ? "Test runs always use their own folder" : "Choose where new recordings are saved"
                        )
                    Button("Show in Finder") { services.library.openFolder() }
                }
                Text("Recordings you already made stay where they are, and stay in the library.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func choose() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Choose"
        panel.message = "Choose a folder for your recordings"
        let response: NSApplication.ModalResponse
        if let window = NSApp.keyWindow {
            response = await panel.beginSheetModal(for: window)
        } else {
            response = await panel.begin()
        }
        // The library follows the setting.
        if response == .OK, let url = panel.url { services.settings.libraryFolder = url }
    }
}
