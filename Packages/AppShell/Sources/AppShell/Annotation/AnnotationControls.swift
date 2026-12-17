import AnnotationKit
import PlatformKit
import SwiftUI

/// Annotation section of the control bar.
struct AnnotationControls: View {
    let services: AppServices

    var body: some View {
        HStack(spacing: 2) {
            ModeButtons(services: services)
            ControlBarDivider()
            ToolButtons(services: services)
            ControlBarDivider()
            ColorButtons(services: services)
            WidthButton(services: services)
            ControlBarDivider()
            HistoryButtons(annotation: services.annotation)
            ControlBarDivider()
            WhiteboardButtons(services: services)
        }
    }
}

private struct ModeButtons: View {
    let services: AppServices

    static func visibilityTitle(_ mode: AnnotationMode) -> String {
        switch mode {
        case .idle: "Show drawings"
        case .pointer: "Hide drawings"
        case .draw: "Stop and hide drawings"
        }
    }

    var body: some View {
        let annotation = services.annotation
        let shortcut = services.hotkeys.shortcutDescription(for: .toggleDraw)
        ControlBarButton(
            "Pointer",
            systemImage: "cursorarrow",
            hint: "use other apps, drawings stay visible" + (shortcut.map { ", \($0)" } ?? ""),
            isSelected: annotation.mode == .pointer
        ) {
            annotation.setMode(.pointer)
        }
        ControlBarButton(
            Self.visibilityTitle(annotation.mode),
            systemImage: annotation.mode == .idle ? "eye.slash" : "eye",
            hint: annotation.mode == .draw ? "Esc" : nil
        ) {
            annotation.setMode(annotation.mode == .idle ? .pointer : .idle)
        }
    }
}

private struct ToolButtons: View {
    let services: AppServices
    @State private var showsShapes = false

    var body: some View {
        let annotation = services.annotation
        ForEach([Tool.select, .pen, .highlighter, .fadePen], id: \.self) { button($0) }
        ControlBarButton(
            "Shapes",
            hint: "S",
            isSelected: isActive(annotation.lastShape)
        ) {
            annotation.pick(annotation.lastShape)
            showsShapes.toggle()
        } icon: {
            Image(systemName: annotation.lastShape.systemImage)
                .frame(width: 32, height: 28)
                .overlay(alignment: .bottomTrailing) { MoreMark() }
        }
        .background(InUseMark(isShown: isWaiting(annotation.lastShape)))
        .controlBarPopup(isPresented: $showsShapes) {
            HStack(spacing: 2) {
                ForEach(Tool.shapes, id: \.self) { shape in
                    ControlBarButton(shape.title, systemImage: shape.systemImage, isSelected: isActive(shape)) {
                        annotation.pick(shape)
                        showsShapes = false
                    }
                }
            }
        }
        ForEach([Tool.text, .laser, .eraser], id: \.self) { button($0) }
    }

    private func button(_ tool: Tool) -> some View {
        ControlBarButton(tool.title, hint: tool.hint, isSelected: isActive(tool)) {
            services.annotation.pick(tool)
        } icon: {
            if tool == .fadePen {
                Image(systemName: tool.systemImage)
                    .mask(
                        LinearGradient(
                            colors: [.black.opacity(0.15), .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            } else {
                Image(systemName: tool.systemImage)
            }
        }
        .background(InUseMark(isShown: isWaiting(tool)))
    }

    private var draws: Bool { services.annotation.mode == .draw || services.annotation.whiteboard.style == .window }

    private func isActive(_ tool: Tool) -> Bool { draws && services.annotation.tool == tool }
    /// Chosen, but the mouse does not draw right now.
    private func isWaiting(_ tool: Tool) -> Bool { !draws && services.annotation.tool == tool }
}

/// The tool that the draw shortcut will bring back.
private struct InUseMark: View {
    let isShown: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(isShown ? 0.1 : 0))
    }
}

/// Says that a button opens a popup.
private struct MoreMark: View {
    var body: some View {
        Image(systemName: "chevron.up")
            .font(.system(size: 6, weight: .bold))
            .opacity(0.6)
            .padding(3)
    }
}

private struct ColorButtons: View {
    let services: AppServices

    var body: some View {
        let settings = services.settings
        HStack(spacing: 0) {
            ForEach(settings.palette.indices, id: \.self) { slot in
                swatch("Color \(slot + 1)", settings.palette[slot], hint: "\(slot + 1)", selection: .palette(slot)) {
                    services.annotation.pick(.palette(slot))
                }
            }
            swatch("Custom color", settings.customColor, hint: "click again to change it", selection: .custom) {
                if settings.colorSelection == .custom { services.annotation.showColorPicker() }
                services.annotation.pick(.custom)
            }
        }
    }

    private func swatch(
        _ title: String,
        _ color: SettingsColor,
        hint: String,
        selection: ColorSelection,
        action: @escaping () -> Void
    ) -> some View {
        let isSelected = services.settings.colorSelection == selection
        return Button(action: action) {
            Swatch(color: Color(cgColor: color.cgColor), isCustom: selection == .custom, isSelected: isSelected)
                .frame(width: 22, height: 28)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(title) (\(hint))")
        .accessibilityLabel(title)
        .accessibilityValue(NSColor(cgColor: color.cgColor)?.accessibilityName ?? "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct Swatch: View {
    let color: Color
    var isCustom = false
    var isSelected = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 14, height: 14)
            .overlay {
                if isCustom {
                    Circle().strokeBorder(
                        AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .pink, .red], center: .center),
                        lineWidth: 3
                    )
                } else {
                    // Keeps white visible on a light bar and black on a dark one.
                    Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1)
                }
            }
            .padding(2)
            .overlay {
                if isSelected { Circle().strokeBorder(Color(nsColor: .controlAccentColor), lineWidth: 2).padding(-1.5) }
            }
    }
}

private struct WidthButton: View {
    let services: AppServices
    @State private var showsWidths = false

    var body: some View {
        let settings = services.settings
        ControlBarButton("Line width", hint: "[ and ]") {
            showsWidths.toggle()
        } icon: {
            sample(settings.currentWidth, length: 16)
                .frame(width: 32, height: 28)
                .overlay(alignment: .bottomTrailing) { MoreMark() }
        }
        .accessibilityValue(WidthPreset.allCases[settings.widthIndex].title)
        .controlBarPopup(isPresented: $showsWidths) {
            VStack(spacing: 2) {
                ForEach(Array(WidthPreset.allCases.enumerated()), id: \.offset) { index, preset in
                    ControlBarButton(preset.title, isSelected: settings.widthIndex == index) {
                        services.annotation.pickWidth(index)
                        showsWidths = false
                    } icon: {
                        HStack {
                            Text(preset.title).font(.callout)
                            Spacer()
                            sample(settings.widthPresets[index], length: 44)
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 150)
                    }
                }
            }
        }
    }

    /// Very wide lines are cut down to the button.
    private func sample(_ width: Double, length: CGFloat) -> some View {
        Capsule().frame(width: length, height: min(max(width, 1), 18))
    }
}

private struct HistoryButtons: View {
    let annotation: AnnotationCoordinator

    var body: some View {
        ControlBarButton("Undo", systemImage: "arrow.uturn.backward", hint: "⌘Z") { annotation.undo() }
            .disabled(!annotation.canUndo)
        ControlBarButton("Redo", systemImage: "arrow.uturn.forward", hint: "⇧⌘Z") { annotation.redo() }
            .disabled(!annotation.canRedo)
        ControlBarButton("Clear drawings", systemImage: "trash") { annotation.clear() }
            .disabled(!annotation.canClear)
    }
}

private struct WhiteboardButtons: View {
    let services: AppServices
    @State private var showsOptions = false

    var body: some View {
        let annotation = services.annotation
        let whiteboard = annotation.whiteboard
        ControlBarButton(
            whiteboard.isVisible ? "Hide whiteboard" : "Show whiteboard",
            systemImage: "inset.filled.rectangle.and.person.filled",
            hint: services.hotkeys.shortcutDescription(for: .toggleWhiteboard),
            isSelected: whiteboard.isVisible
        ) {
            annotation.toggleWhiteboard()
        }
        if whiteboard.isVisible, let document = whiteboard.document {
            ControlBarButton("Previous page", systemImage: "chevron.left", hint: "←") { whiteboard.goToPreviousPage() }
                .disabled(!document.canGoToPreviousPage)
            Text("\(document.currentPageIndex + 1) / \(document.pages.count)")
                .font(.system(size: 12).monospacedDigit())
                .accessibilityLabel("Page \(document.currentPageIndex + 1) of \(document.pages.count)")
            ControlBarButton(
                document.currentPageIndex == document.pages.count - 1 ? "New page" : "Next page",
                systemImage: document.currentPageIndex == document.pages.count - 1 ? "plus" : "chevron.right",
                hint: "→"
            ) {
                whiteboard.goToNextPage()
            }
            .disabled(!document.canGoToNextPage && whiteboard.controller.textSession == nil)
            ControlBarButton("Whiteboard options", systemImage: "slider.horizontal.3", isSelected: showsOptions) {
                showsOptions.toggle()
            }
            .controlBarPopup(isPresented: $showsOptions) {
                WhiteboardOptions(services: services) { showsOptions = false }
            }
        }
    }
}

/// The popup with everything about the board that is changed less often.
struct WhiteboardOptions: View {
    let services: AppServices
    var onClose: () -> Void = {}
    @State private var asksToDelete = false

    var body: some View {
        let board = BoardSettings(settings: services.settings)
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, verticalSpacing: 10) {
                row("Color", selection: board.board) {
                    ForEach(BoardBackground.Board.allCases, id: \.self) { Text($0.title) }
                }
                row("Pattern", selection: board.pattern) {
                    ForEach(BoardBackground.Pattern.allCases, id: \.self) { Text($0.title) }
                }
                row("Show", selection: windowed) {
                    Text("Full Screen").tag(false)
                    Text("In a Window").tag(true)
                }
            }
            Divider()
            if asksToDelete {
                HStack {
                    Text("Delete for good?").lineLimit(1)
                    Spacer()
                    Button("Cancel") { asksToDelete = false }
                    Button("Delete Page", role: .destructive) {
                        services.annotation.whiteboard.deletePage()
                        onClose()
                    }
                }
            } else {
                Button("Delete This Page…", systemImage: "trash") { asksToDelete = true }
            }
        }
        .frame(width: 300)
    }

    private func row<Value: Hashable>(
        _ title: String,
        selection: Binding<Value>,
        @ViewBuilder options: () -> some View
    ) -> some View {
        GridRow {
            Text(title).accessibilityHidden(true)
            Picker(title, selection: selection, content: options)
                .labelsHidden()
                .pickerStyle(.segmented)
        }
    }

    private var windowed: Binding<Bool> {
        Binding {
            services.settings.whiteboardIsWindowed
        } set: {
            services.annotation.setWhiteboardWindowed($0)
        }
    }
}
