import SwiftUI

/// A button of the control bar. The title is its tooltip and VoiceOver label.
struct ControlBarButton<Icon: View>: View {
    private let title: String
    private let hint: String?
    private let isSelected: Bool
    private let action: () -> Void
    private let icon: Icon

    /// `hint` is added to the tooltip, usually the keyboard shortcut.
    init(
        _ title: String,
        hint: String? = nil,
        isSelected: Bool = false,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.title = title
        self.hint = hint
        self.isSelected = isSelected
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) { icon }
            .buttonStyle(ControlBarButtonStyle(isSelected: isSelected))
            .help(hint.map { "\(title) (\($0))" } ?? title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension ControlBarButton where Icon == Image {
    init(
        _ title: String,
        systemImage: String,
        hint: String? = nil,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) {
        self.init(title, hint: hint, isSelected: isSelected, action: action) { Image(systemName: systemImage) }
    }
}

struct ControlBarButtonStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, isSelected: isSelected)
    }

    private struct Label: View {
        let configuration: Configuration
        let isSelected: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(minWidth: 28, minHeight: 28)
                .background(fill, in: .rect(cornerRadius: 7, style: .continuous))
                .opacity(isEnabled ? 1 : 0.35)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }

        /// Not the tint, which turns gray because the bar is never the key window.
        private var fill: Color {
            if isSelected { return Color(nsColor: .controlAccentColor).opacity(configuration.isPressed ? 0.8 : 1) }
            if configuration.isPressed { return .primary.opacity(0.18) }
            return isHovered && isEnabled ? .primary.opacity(0.08) : .clear
        }
    }
}

struct ControlBarDivider: View {
    var body: some View {
        Divider().frame(height: 20).padding(.horizontal, 4)
    }
}
