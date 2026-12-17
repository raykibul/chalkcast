import CameraKit
import PlatformKit
import SwiftUI

// The choices that the menu, the control bar's popover and the settings share.

extension BackgroundMode {
    var title: String {
        switch self {
        case .none: "Original"
        case .blur: "Blur"
        case .remove: "Remove"
        case .replace: "Replace"
        }
    }
}

extension BubbleShape {
    var title: String {
        switch self {
        case .circle: "Circle"
        case .roundedRect: "Rectangle"
        }
    }

    var icon: String {
        switch self {
        case .circle: "circle"
        case .roundedRect: "rectangle"
        }
    }
}

extension BubbleSize {
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        // Short, because the control bar's popup is narrow.
        case .extraLarge: "XL"
        }
    }
}

extension BubbleCorner {
    var title: String {
        switch self {
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomLeft: "Bottom Left"
        case .bottomRight: "Bottom Right"
        }
    }
}

extension PersonOutline.Style {
    var title: String {
        switch self {
        case .line: "Line"
        case .glow: "Glow"
        }
    }
}

/// The colors offered for the outline.
enum OutlineColor: String, CaseIterable {
    case white, yellow, green, blue, purple, pink

    var color: SettingsColor {
        switch self {
        case .white: .init(red: 1, green: 1, blue: 1)
        case .yellow: .init(red: 1, green: 0.8, blue: 0.2)
        case .green: .init(red: 0.2, green: 0.85, blue: 0.45)
        case .blue: .init(red: 0.25, green: 0.6, blue: 1)
        case .purple: .init(red: 0.66, green: 0.4, blue: 1)
        case .pink: .init(red: 1, green: 0.35, blue: 0.6)
        }
    }
}

extension BuiltInBackground {
    var title: String {
        switch self {
        case .chalkboard: "Chalkboard"
        case .bookshelf: "Bookshelf"
        case .sunnyWall: "Sunny Wall"
        case .calmGradient: "Calm Blue"
        }
    }

    @MainActor private static let thumbnails = Dictionary(
        uniqueKeysWithValues: allCases.map { ($0, $0.makeImage(width: 192, height: 108)) }
    )
    @MainActor var thumbnail: CGImage? { Self.thumbnails[self] ?? nil }
}

extension SettingsStore {
    var shapeChoice: BubbleShape {
        get { value(\.bubbleShape, default: .circle) }
        set { bubbleShape = newValue.rawValue }
    }

    /// Nil after resizing the bubble freely.
    var sizeChoice: BubbleSize? {
        get { bubbleCustomHeight == nil ? value(\.bubbleSize, default: .medium) : nil }
        set {
            guard let newValue else { return }
            bubbleSize = newValue.rawValue
            bubbleCustomHeight = nil
        }
    }

    /// Nil for no outline.
    var outlineChoice: PersonOutline.Style? {
        get { PersonOutline.Style(rawValue: cameraOutline) }
        set { cameraOutline = newValue?.rawValue ?? "none" }
    }

    /// The color in use, or the one to start with.
    var replacementColor: SettingsColor {
        if case .color(let color) = backgroundReplacement { color } else { .init(red: 0.16, green: 0.32, blue: 0.27) }
    }
}

struct BackgroundModePicker: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Background", selection: $settings.backgroundMode) {
            ForEach(BackgroundMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

/// The border around a person whose background is removed.
struct OutlinePicker: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Outline", selection: $settings.outlineChoice) {
            Text("None").tag(PersonOutline.Style?.none)
            ForEach(PersonOutline.Style.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }
}

struct OutlineColorPicker: View {
    let settings: SettingsStore

    var body: some View {
        HStack(spacing: 6) {
            ForEach(OutlineColor.allCases, id: \.self) { choice in
                let isSelected = settings.cameraOutlineColor == choice.color
                Button {
                    settings.cameraOutlineColor = choice.color
                } label: {
                    Circle()
                        .fill(Color(cgColor: choice.color.cgColor))
                        .overlay { Circle().strokeBorder(.separator) }
                        .frame(width: 20, height: 20)
                        .padding(3)
                        .overlay {
                            if isSelected {
                                Circle().strokeBorder(Color(nsColor: .controlAccentColor), lineWidth: 2)
                            }
                        }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help(choice.rawValue.capitalized)
                .accessibilityLabel("\(choice.rawValue.capitalized) outline")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

struct BubbleShapePicker: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Shape", selection: $settings.shapeChoice) {
            ForEach(BubbleShape.allCases, id: \.self) { shape in
                Label(shape.title, systemImage: shape.icon).tag(shape)
            }
        }
    }
}

struct BubbleSizePicker: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        Picker("Size", selection: $settings.sizeChoice) {
            ForEach(BubbleSize.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
    }
}

/// The slider for the blur, or why there is none.
struct BlurStrengthSlider: View {
    let camera: CameraCoordinator
    @Bindable var settings: SettingsStore

    var body: some View {
        if camera.isSystemPortraitActive {
            Label(
                "The Portrait effect in Control Center already blurs your background, so Chalkcast’s own blur is off.",
                systemImage: "info.circle"
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Slider(value: $settings.blurStrength, in: 0...1) {
                Text("Strength")
            } minimumValueLabel: {
                Text("Light").font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text("Strong").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Pictures to choose from, the teacher's own picture, and a color.
struct ReplacementPicker: View {
    let camera: CameraCoordinator
    @Bindable var settings: SettingsStore

    private let columns = [GridItem(.adaptive(minimum: 72), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(BuiltInBackground.allCases, id: \.self) { background in
                    tile(background.title, isSelected: settings.backgroundReplacement == .builtIn(background.rawValue))
                    {
                        settings.backgroundReplacement = .builtIn(background.rawValue)
                    } content: {
                        if let image = background.thumbnail { Image(decorative: image, scale: 2).resizable() }
                    }
                }
                tile(ownPictureTitle, isSelected: hasOwnPicture) {
                    if canReuseOwnPicture { camera.reuseOwnPicture() } else { camera.chooseOwnPicture() }
                } content: {
                    if let picture = camera.ownPicture {
                        Image(decorative: picture.cgImage, scale: 2).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.badge.plus").imageScale(.large).foregroundStyle(.secondary)
                    }
                }
                tile("Color", isSelected: hasColor) {
                    settings.backgroundReplacement = .color(settings.replacementColor)
                } content: {
                    Color(cgColor: settings.replacementColor.cgColor)
                }
            }
            if hasColor {
                // Not a `ColorPicker`: its panel opens below the overlay and is recorded.
                Button("Choose Color…", action: camera.chooseColor)
            }
            if camera.isOwnPictureMissing {
                Label("That picture can’t be opened. Choose another one.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hasOwnPicture: Bool { if case .image = settings.backgroundReplacement { true } else { false } }
    /// The first click brings the earlier picture back, the next one chooses another.
    private var canReuseOwnPicture: Bool { camera.ownPicture != nil && !hasOwnPicture }
    private var ownPictureTitle: String {
        if canReuseOwnPicture { return "Own Picture" }
        return hasOwnPicture ? "Choose Another Picture…" : "Choose Own Picture…"
    }
    private var hasColor: Bool { if case .color = settings.backgroundReplacement { true } else { false } }

    private func tile(
        _ title: String,
        isSelected: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { content() }
                .background(.quaternary)
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
                .padding(3)
                .overlay {
                    // Not the tint, which is gray in the control bar's popup because that is never the key window.
                    if isSelected {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(
                            Color(nsColor: .controlAccentColor),
                            lineWidth: 2
                        )
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
