import AnnotationKit
import PlatformKit
import SwiftUI

struct DrawingSettingsPane: View {
    let services: AppServices

    var body: some View {
        @Bindable var settings = services.settings
        let board = BoardSettings(settings: settings)
        Form {
            Section {
                LabeledContent("Palette") {
                    HStack(spacing: 6) {
                        ForEach(settings.palette.indices, id: \.self) { slot in
                            ColorPicker("Color \(slot + 1)", selection: color(slot), supportsOpacity: false)
                                .labelsHidden()
                                .help("Color \(slot + 1) (key \(slot + 1))")
                        }
                    }
                }
                ForEach(Array(WidthPreset.allCases.enumerated()), id: \.offset) { index, preset in
                    LabeledContent(preset.title) {
                        valueSlider(width(index), in: 1...40, label: "\(preset.title) line width") {
                            "\(Int($0.rounded())) pt"
                        }
                    }
                }
            } header: {
                Text("Colors and Line Widths")
            } footer: {
                Button("Restore Defaults") {
                    settings.palette = SettingsStore.defaultPalette
                    settings.widthPresets = SettingsStore.defaultWidthPresets
                }
                .disabled(
                    settings.palette == SettingsStore.defaultPalette
                        && settings.widthPresets == SettingsStore.defaultWidthPresets
                )
            }
            Section("Disappearing Ink") {
                LabeledContent("Laser trail fades after") {
                    valueSlider($settings.laserDuration, in: 0.2...5, label: "Laser trail", text: seconds)
                }
                LabeledContent("Fade pen disappears after") {
                    valueSlider($settings.fadePenDuration, in: 0.5...15, label: "Fade pen", text: seconds)
                }
            }
            Section("Whiteboard") {
                Picker("Color", selection: board.board) {
                    ForEach(BoardBackground.Board.allCases, id: \.self) { Text($0.title) }
                }
                Picker("Pattern", selection: board.pattern) {
                    ForEach(BoardBackground.Pattern.allCases, id: \.self) { Text($0.title) }
                }
                Picker("Open", selection: windowed) {
                    Text("Full screen").tag(false)
                    Text("In a window").tag(true)
                }
            }
        }
    }

    private func valueSlider(
        _ value: Binding<Double>,
        in range: ClosedRange<Double>,
        label: String,
        text: @escaping (Double) -> String
    ) -> some View {
        HStack {
            Slider(value: value, in: range) { Text(label) }
                .labelsHidden()
                .frame(width: 190)
                .accessibilityValue(text(value.wrappedValue))
            Text(text(value.wrappedValue))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }

    private func seconds(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) s" }

    private func color(_ slot: Int) -> Binding<CGColor> {
        Binding {
            services.settings.palette[slot].cgColor
        } set: {
            guard let color = NSColor(cgColor: $0)?.usingColorSpace(.sRGB) else { return }
            services.settings.palette[slot] = SettingsColor(color)
        }
    }

    private func width(_ index: Int) -> Binding<Double> {
        Binding {
            services.settings.widthPresets[index]
        } set: {
            services.settings.widthPresets[index] = $0.rounded()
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
