import LibraryKit
import SwiftUI

/// Content of the library window.
struct LibraryView: View {
    let library: LibraryCoordinator

    @State private var search = ""
    @State private var selection: Set<UUID> = []
    @FocusState private var isSearching: Bool

    private var sort: LibrarySort { library.services.settings.value(\.librarySort, default: .newestFirst) }

    private var recordings: [RecordingSummary] {
        library.store?.items(matching: search, sortedBy: sort).map(RecordingSummary.init) ?? []
    }

    var body: some View {
        // Once, since a library can hold thousands.
        let recordings = recordings
        let selected = recordings.filter { selection.contains($0.id) }
        NavigationStack {
            VStack(spacing: 0) {
                ForEach(library.problems, id: \.self) { ProblemBanner(problem: $0) { library.openFolder() } }
                content(recordings)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolbar { toolbar(selected) }
            .searchable(text: $search, placement: .toolbar, prompt: "Search titles")
            .searchFocused($isSearching)
            .background {
                Button("Search") { isSearching = true }
                    .keyboardShortcut("f")
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func content(_ recordings: [RecordingSummary]) -> some View {
        if library.store == nil {
            ContentUnavailableView {
                Label("The Library Can't Be Opened", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Your recordings are still in their folder.")
            } actions: {
                Button("Open Recordings Folder") { library.openFolder() }
            }
        } else if recordings.isEmpty, !search.isEmpty {
            ContentUnavailableView.search(text: search)
        } else if recordings.isEmpty, library.hasScanned {
            ContentUnavailableView {
                Label("No Recordings Yet", systemImage: "film.stack")
            } description: {
                Text(
                    "Start a recording from the Chalkcast menu in the menu bar. When you stop, the lesson appears here."
                )
            } actions: {
                Button("Open Recordings Folder") { library.openFolder() }
            }
        } else {
            RecordingGrid(library: library, recordings: recordings, selection: $selection)
        }
    }

    /// `selected` is in the order shown.
    @ToolbarContentBuilder
    private func toolbar(_ selected: [RecordingSummary]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ShareButton(isEnabled: selected.contains { !$0.isMissing }) {
                await library.filesToSend(selected.map(\.id), for: .sharing, on: library.libraryWindow?.window)
            }
            Button("Move to Trash", systemImage: "trash") {
                Task { await library.delete(selected.map(\.id), on: library.libraryWindow?.window) }
            }
            .help("Move the selected recordings to the Trash (⌘⌫)")
            .disabled(selected.isEmpty)
            Menu("Sort", systemImage: "arrow.up.arrow.down") {
                Picker(
                    "Sort by",
                    selection: Binding {
                        sort
                    } set: {
                        library.services.settings.librarySort = $0.rawValue
                    }
                ) {
                    Text("Newest First").tag(LibrarySort.newestFirst)
                    Text("Oldest First").tag(LibrarySort.oldestFirst)
                    Text("Title").tag(LibrarySort.title)
                }
                .pickerStyle(.inline)
            }
            .help("Change the order")
        }
    }
}

private struct ProblemBanner: View {
    let problem: LibraryCoordinator.Problem
    let openFolder: () -> Void

    private var text: String {
        switch problem {
        case .databaseUnavailable:
            "The library's database couldn't be opened, so this list was rebuilt from your files. Your recordings are safe."
        case .folderUnreadable:
            "The recordings folder can't be read, so this list may be out of date. Check the folder in Settings."
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .accessibilityLabel("Warning")
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Open Folder", action: openFolder)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.yellow.opacity(0.15))
        .overlay(alignment: .bottom) { Divider() }
    }
}
