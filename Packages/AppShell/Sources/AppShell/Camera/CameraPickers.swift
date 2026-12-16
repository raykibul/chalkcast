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

    var replacementColor: CGColor {
        get {
            if case .color(let color) = backgroundReplacement { return color.cgColor }
            return CGColor(srgbRed: 0.16, green: 0.32, blue: 0.27, alpha: 1)
        }
        set {
            guard let color = NSColor(cgColor: newValue)?.usingColorSpace(.sRGB) else { return }
            // Colors from a display with a wide gamut can lie just outside.
            func part(_ value: CGFloat) -> Double { min(max(Double(value), 0), 1) }
            backgroundReplacement = .color(
                SettingsColor(
                    red: part(color.redComponent),
                    green: part(color.greenComponent),
                    blue: part(color.blueComponent)
                )
            )
        }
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
                    settings.replacementColor = settings.replacementColor
                } content: {
                    Color(cgColor: settings.replacementColor)
                }
            }
            if hasColor {
                ColorPicker("Background color", selection: $settings.replacementColor, supportsOpacity: false)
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
                    if isSelected { RoundedRectangle(cornerRadius: 9).strokeBorder(.tint, lineWidth: 2) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
