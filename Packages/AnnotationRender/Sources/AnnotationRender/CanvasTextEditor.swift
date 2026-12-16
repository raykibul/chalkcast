import AnnotationKit
import AppKit

/// The text field shown while a text figure is typed. Being an `NSTextView`, it has a real insertion point, selection,
/// dictation and input methods. It is laid out so that the text does not jump when it becomes a figure.
final class CanvasTextEditor: NSTextView {
    /// Room for the insertion point after the last letter.
    private static let caretSpace: CGFloat = 4

    private let controller: ToolController
    let figureID: Figure.ID
    /// The style that the editor currently shows.
    private(set) var style: Figure.Style?
    /// Keeps the TextKit 1 objects alive; the view itself holds its storage weakly.
    private let storage: NSTextStorage
    /// Separate from the window's, so ⌘Z never reaches back into text that was finished earlier.
    private let typingHistory = UndoManager()
    override var undoManager: UndoManager? { typingHistory }

    init(controller: ToolController, session: TextEditingSession) {
        self.controller = controller
        figureID = session.figure.id
        storage = NSTextStorage()
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let unlimited = CGFloat.greatestFiniteMagnitude
        let container = NSTextContainer(size: NSSize(width: unlimited, height: unlimited))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)

        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        // Lessons contain code, formulas and foreign words, which automatic changes would damage.
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        string = session.figure.text ?? ""
        show(session)
        setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
        setAccessibilityLabel("Text on canvas")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Takes over color, font size and position.
    func show(_ session: TextEditingSession) {
        let figure = session.figure
        let placement = figure.textPlacement
        let layout = TextLayout(string, fontSize: placement.fontSize)
        if figure.style != style {
            style = figure.style
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = layout.lineHeight
            paragraph.maximumLineHeight = layout.lineHeight
            let attributes: [NSAttributedString.Key: Any] = [
                .font: layout.font as NSFont,
                .foregroundColor: NSColor(cgColor: figure.style.color.cgColor) ?? .red,
                .paragraphStyle: paragraph,
            ]
            defaultParagraphStyle = paragraph
            typingAttributes = attributes
            storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
            insertionPointColor = NSColor(cgColor: figure.style.color.cgColor) ?? .red
        }
        // Line breaks inside marked text and fallback fonts can need more room than the plain layout.
        var used = CGSize.zero
        if let layoutManager, let textContainer {
            layoutManager.ensureLayout(for: textContainer)
            used = layoutManager.usedRect(for: textContainer).size
        }
        frame = CGRect(
            origin: placement.origin,
            size: CGSize(
                width: max(layout.size.width, used.width) + Self.caretSpace,
                height: max(layout.size.height, used.height)
            )
        )
    }

    /// Also called while an input method is composing, so unfinished text is never lost.
    override func didChangeText() {
        super.didChangeText()
        controller.updateText(string)
        if let session = controller.textSession { show(session) }
    }

    /// Esc ends typing and keeps the text. While an input method is composing, it gets the key first.
    override func cancelOperation(_ sender: Any?) { controller.commitText() }

    /// A menu bar app may have no Edit menu that would provide these.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch (modifiers, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "x"): cut(nil)
        case (.command, "c"): copy(nil)
        case (.command, "v"): pasteAsPlainText(nil)
        case (.command, "a"): selectAll(nil)
        case (.command, "z"): undoManager?.undo()
        case ([.command, .shift], "z"): undoManager?.redo()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
}
