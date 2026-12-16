import AppKit

/// One recording in the grid: picture with duration, title and date.
final class RecordingCell: NSCollectionViewItem, NSTextFieldDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("Recording")
    private static let textHeight: CGFloat = 42
    private static let inset: CGFloat = 6

    static func height(forWidth width: CGFloat) -> CGFloat {
        (width - 2 * inset) * 9 / 16 + textHeight + 2 * inset
    }

    /// Called with what the user typed.
    var renamed: (String) -> Void = { _ in }

    private let picture = PictureView()
    private let titleField = NSTextField(string: "")
    private let detail = NSTextField(labelWithString: "")
    private var recording: RecordingSummary?
    private var loading: Task<Void, Never>?

    override func loadView() {
        let root = CellView()
        root.press = { [weak self] in
            if let self, let recording { library?.review(recording.id) }
        }
        titleField.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.delegate = self
        titleField.cell?.sendsActionOnEndEditing = false
        stopEditing()
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail

        for part in [picture, titleField, detail] {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
            NSLayoutConstraint.activate([
                part.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
                part.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.inset),
            ])
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.inset),
            picture.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.inset - Self.textHeight),
            titleField.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 6),
            detail.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 2),
        ])
        view = root
    }

    private weak var library: LibraryCoordinator?

    func show(_ recording: RecordingSummary, library: LibraryCoordinator) {
        let isSame = self.recording?.id == recording.id
        let needsPicture =
            !isSame || self.recording?.isMissing != recording.isMissing
            || (recording.thumbnailPath == nil && self.recording?.thumbnailPath != nil)
        self.library = library
        self.recording = recording
        if titleField.currentEditor() == nil { titleField.stringValue = recording.title }
        titleField.textColor = recording.isMissing ? .secondaryLabelColor : .labelColor
        detail.stringValue = recording.isMissing ? "File not found" : recording.dateText
        view.toolTip =
            recording.isMissing
            ? "The file was moved or deleted outside Chalkcast."
            : "\(recording.title)\n\(recording.detailText)"
        view.setAccessibilityLabel(recording.spokenText)
        picture.duration = recording.isMissing ? nil : TimeText.clock(recording.duration)
        picture.isMissing = recording.isMissing
        if needsPicture { loadPicture(recording, keepingOld: isSame) }
    }

    private func loadPicture(_ recording: RecordingSummary, keepingOld: Bool) {
        loading?.cancel()
        let cached = library?.thumbnails.cached(recording)
        if cached != nil || !keepingOld { picture.image = cached }
        guard cached == nil, !recording.isMissing, let library, let store = library.store else { return }
        loading = Task { [weak self] in
            let image = await library.thumbnails.load(recording.id, from: store)
            guard !Task.isCancelled, let self, self.recording?.id == recording.id else { return }
            picture.image = image
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        recording = nil
        picture.image = nil
        stopEditing()
    }

    override var isSelected: Bool { didSet { (view as? CellView)?.isHighlighted = isSelected || isTargeted } }
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet { (view as? CellView)?.isHighlighted = isSelected || isTargeted }
    }
    private var isTargeted: Bool { highlightState == .forSelection }

    // MARK: - Renaming

    func editTitle() {
        guard recording?.isMissing == false else { return }
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.isBezeled = true
        titleField.bezelStyle = .roundedBezel
        titleField.drawsBackground = true
        view.window?.makeFirstResponder(titleField)
        titleField.currentEditor()?.selectAll(nil)
    }

    private func stopEditing() {
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.isBezeled = false
        titleField.isBordered = false
        titleField.drawsBackground = false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard titleField.isEditable else { return }
        let text = titleField.stringValue
        finishEditing()
        if text != recording?.title { renamed(text) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.cancelOperation(_:)) else { return false }
        titleField.abortEditing()
        titleField.stringValue = recording?.title ?? ""
        finishEditing()
        return true
    }

    private func finishEditing() {
        stopEditing()
        // Back to the grid, so that the arrow keys work again.
        Task { if let collectionView { view.window?.makeFirstResponder(collectionView) } }
    }
}

/// Background of a cell, and the cell for VoiceOver.
private final class CellView: NSView {
    var press: () -> Void = {}
    var isHighlighted = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens the recording")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draw(_ dirtyRect: NSRect) {
        guard isHighlighted else { return }
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override func isAccessibilitySelected() -> Bool { isHighlighted }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}

/// Thumbnail with rounded corners and the duration in a corner.
private final class PictureView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var duration: String? { didSet { needsDisplay = true } }
    var isMissing = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).addClip()
        NSColor.quaternarySystemFill.setFill()
        bounds.fill(using: .sourceOver)
        if isMissing {
            drawSymbol("questionmark.folder")
        } else if let image {
            let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(
                in: CGRect(
                    x: bounds.midX - size.width / 2,
                    y: bounds.midY - size.height / 2,
                    width: size.width,
                    height: size.height
                )
            )
        } else {
            drawSymbol("film")
        }
        drawDuration()
    }

    private func drawSymbol(_ name: String) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 28, weight: .light)
            .applying(.init(hierarchicalColor: .secondaryLabelColor))
        guard
            let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return }
        symbol.draw(
            in: CGRect(
                x: bounds.midX - symbol.size.width / 2,
                y: bounds.midY - symbol.size.height / 2,
                width: symbol.size.width,
                height: symbol.size.height
            )
        )
    }

    private func drawDuration() {
        guard let duration else { return }
        let text = NSAttributedString(
            string: duration,
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white,
            ]
        )
        let size = text.size()
        let badge = CGRect(x: bounds.maxX - size.width - 16, y: 6, width: size.width + 10, height: size.height + 4)
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        text.draw(at: CGPoint(x: badge.minX + 5, y: badge.minY + 2))
    }
}
