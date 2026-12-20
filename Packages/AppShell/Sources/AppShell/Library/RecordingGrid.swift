import AppKit
import LibraryKit
import SwiftUI

/// The recordings as a grid with the selection, keyboard and drag behavior of Finder's icon view.
struct RecordingGrid: NSViewRepresentable {
    let library: LibraryCoordinator
    let recordings: [RecordingSummary]
    @Binding var selection: Set<UUID>

    func makeCoordinator() -> Coordinator { Coordinator(library: library) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = context.coordinator.collectionView
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.selectionChanged = { if selection != $0 { selection = $0 } }
        coordinator.show(recordings)
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDelegate {
        let collectionView = RecordingCollectionView()
        var selectionChanged: (Set<UUID>) -> Void = { _ in }
        private let library: LibraryCoordinator
        private var recordings: [UUID: RecordingSummary] = [:]
        private var order: [UUID] = []
        private var source: NSCollectionViewDiffableDataSource<Int, UUID>!

        init(library: LibraryCoordinator) {
            self.library = library
            super.init()
            collectionView.collectionViewLayout = Self.layout()
            collectionView.isSelectable = true
            collectionView.allowsMultipleSelection = true
            collectionView.allowsEmptySelection = true
            collectionView.backgroundColors = [.clear]
            collectionView.register(RecordingCell.self, forItemWithIdentifier: RecordingCell.identifier)
            collectionView.delegate = self
            // Always a copy: the library keeps its file, whatever it is dropped on.
            collectionView.setDraggingSourceOperationMask(.copy, forLocal: false)
            collectionView.setDraggingSourceOperationMask([], forLocal: true)
            collectionView.setAccessibilityLabel("Recordings")
            collectionView.actions = self
            source = NSCollectionViewDiffableDataSource(collectionView: collectionView) {
                [weak self] view, path, id in
                let cell = view.makeItem(withIdentifier: RecordingCell.identifier, for: path)
                if let self, let cell = cell as? RecordingCell, let recording = self.recordings[id] {
                    cell.show(recording, library: self.library)
                    cell.renamed = { [weak self] in self?.rename(id, to: $0) }
                }
                return cell
            }
        }

        /// As many columns as fit, sharing the width.
        private static func layout() -> NSCollectionViewLayout {
            NSCollectionViewCompositionalLayout { _, environment in
                let (spacing, inset, narrowest) = (16.0, 20.0, 190.0)
                let width = environment.container.effectiveContentSize.width - 2 * inset
                let columns = max(1, Int((width + spacing) / (narrowest + spacing)))
                let cell = (width - spacing * Double(columns - 1)) / Double(columns)
                let item = NSCollectionLayoutItem(
                    layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .fractionalHeight(1))
                )
                let group = NSCollectionLayoutGroup.horizontal(
                    layoutSize: .init(
                        widthDimension: .fractionalWidth(1),
                        heightDimension: .absolute(max(80, RecordingCell.height(forWidth: cell)))
                    ),
                    subitem: item,
                    count: columns
                )
                group.interItemSpacing = .fixed(spacing)
                let section = NSCollectionLayoutSection(group: group)
                section.interGroupSpacing = spacing
                section.contentInsets = .init(top: 12, leading: inset, bottom: inset, trailing: inset)
                return section
            }
        }

        func show(_ list: [RecordingSummary]) {
            let updated = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
            let changed = list.filter { recordings[$0.id] != nil && recordings[$0.id] != $0 }.map(\.id)
            let isReordered = order != list.map(\.id)
            guard isReordered || !changed.isEmpty else { return }
            let isFirst = order.isEmpty
            recordings = updated
            order = list.map(\.id)
            if isReordered {
                var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
                snapshot.appendSections([0])
                snapshot.appendItems(order)
                source.apply(snapshot, animatingDifferences: !isFirst && collectionView.window != nil)
            }
            // Updated in place, which keeps selection and focus.
            for id in changed { cell(id)?.show(updated[id]!, library: library) }
            reportSelection()
        }

        private func cell(_ id: UUID) -> RecordingCell? {
            source.indexPath(for: id).flatMap { collectionView.item(at: $0) as? RecordingCell }
        }

        // MARK: Selection and dragging

        /// Selected recordings in the order shown.
        var selected: [UUID] {
            collectionView.selectionIndexPaths.sorted().compactMap { source.itemIdentifier(for: $0) }
        }

        private func reportSelection() {
            let selected = Set(selected)
            // Not while SwiftUI is updating.
            Task { selectionChanged(selected) }
        }

        func collectionView(_ view: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) { reportSelection() }
        func collectionView(_ view: NSCollectionView, didDeselectItemsAt paths: Set<IndexPath>) { reportSelection() }

        func collectionView(
            _ view: NSCollectionView,
            canDragItemsAt paths: Set<IndexPath>,
            with event: NSEvent
        ) -> Bool {
            library.mayDrag(paths.sorted().compactMap { source.itemIdentifier(for: $0) })
        }

        func collectionView(
            _ view: NSCollectionView,
            pasteboardWriterForItemAt path: IndexPath
        ) -> (any NSPasteboardWriting)? {
            source.itemIdentifier(for: path).flatMap { recordings[$0] }.flatMap { $0.isMissing ? nil : $0.url as NSURL }
        }

        // MARK: Actions

        func rename(_ id: UUID, to title: String) {
            Task {
                await library.rename(id, to: title, on: collectionView.window)
                // Shows the old name again if the new one was refused.
                if let recording = library.summary(id) { cell(id)?.show(recording, library: library) }
            }
        }

        func editTitle() {
            guard let id = selected.first, selected.count == 1 else { return }
            cell(id)?.editTitle()
        }

        func open() { for id in selected { library.review(id) } }

        func openStudio() {
            guard let id = selected.first else { return }
            if let review = library.reviews[id] {
                Task { await review.openStudio() }
            } else {
                library.openStudio(id)
            }
        }
        func reveal() { library.revealInFinder(selected) }

        func copy() {
            let ids = selected
            Task { await library.copyFiles(ids, on: collectionView.window) }
        }

        func share() {
            let ids = selected
            Task {
                let files = await library.filesToSend(ids, for: .sharing, on: collectionView.window)
                guard !files.isEmpty, let id = ids.first, let view = cell(id)?.view else { return }
                NSSharingServicePicker(items: files).show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
            }
        }

        func delete() {
            let ids = selected
            Task { await library.delete(ids, on: collectionView.window) }
        }

        func menu() -> NSMenu {
            let menu = NSMenu()
            let ids = selected
            let files = library.files(ids)
            menu.addItem(ActionItem("Open", symbol: "play.rectangle") { [weak self] in self?.open() })
            if ids.count == 1, !files.isEmpty {
                menu.addItem(ActionItem("Rename", symbol: "pencil") { [weak self] in self?.editTitle() })
                menu.addItem(ActionItem("Edit in Studio", symbol: "film.stack") { [weak self] in self?.openStudio() })
            }
            if !files.isEmpty {
                menu.addItem(.separator())
                menu.addItem(ActionItem("Show in Finder", symbol: "folder") { [weak self] in self?.reveal() })
                menu.addItem(ActionItem("Copy", symbol: "doc.on.doc") { [weak self] in self?.copy() })
                menu.addItem(ActionItem("Share…", symbol: "square.and.arrow.up") { [weak self] in self?.share() })
            }
            menu.addItem(.separator())
            menu.addItem(
                ActionItem(files.isEmpty ? "Remove from Library…" : "Move to Trash…", symbol: "trash") {
                    [weak self] in self?.delete()
                }
            )
            return menu
        }
    }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, symbol: String, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func choose() { run() }
}

/// Adds Finder's keys to the collection view.
final class RecordingCollectionView: NSCollectionView, NSMenuItemValidation {
    fileprivate(set) weak var actions: RecordingGrid.Coordinator?

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, indexPathForItem(at: point) != nil { actions?.open() }
    }

    /// A right click outside the selection selects what is under the pointer, as in Finder.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return nil }
        if !selectionIndexPaths.contains(path) {
            deselectAll(nil)
            selectItems(at: [path], scrollPosition: [])
            delegate?.collectionView?(self, didSelectItemsAt: [path])
        }
        return actions?.menu()
    }

    override func keyDown(with event: NSEvent) {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
        switch (event.specialKey, event.charactersIgnoringModifiers) {
        case (.carriageReturn?, _) where isPlain, (.enter?, _) where isPlain: actions?.editTitle()
        case (_, " ") where isPlain: actions?.open()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Text fields in the same window have their own use for these keys.
        guard window?.firstResponder === self, !selectionIndexPaths.isEmpty,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return super.performKeyEquivalent(with: event) }
        switch (event.specialKey, event.charactersIgnoringModifiers) {
        case (.delete?, _), (.backspace?, _): actions?.delete()
        case (.downArrow?, _), (_, "o"): actions?.open()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    @objc func copy(_ sender: Any?) { actions?.copy() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? !selectionIndexPaths.isEmpty : true
    }
}
