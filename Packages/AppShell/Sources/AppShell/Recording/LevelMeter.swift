import CaptureKit
import Observation
import SwiftUI

/// The microphone level, apart from everything else so that only the meter redraws 15 times a second.
@MainActor
@Observable
final class LevelMeterModel {
    private(set) var level = AudioLevel(rms: 0, peak: 0)

    func update(_ level: AudioLevel) { self.level = level }
    func reset() { level = AudioLevel(rms: 0, peak: 0) }

    /// 0 at -60 dB, where a quiet room is, and 1 at full scale.
    var loudness: Double { Self.position(level.rmsDecibels) }
    var peak: Double { Self.position(level.peakDecibels) }

    static func position(_ decibels: Float) -> Double { Double(min(max((decibels + 60) / 60, 0), 1)) }
}

struct LevelMeter: View {
    let model: LevelMeterModel

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.12))
                LinearGradient(
                    stops: [
                        .init(color: .green, location: 0.6),
                        .init(color: .yellow, location: 0.85),
                        .init(color: .red, location: 1),
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .mask(alignment: .leading) {
                    Capsule().frame(width: geometry.size.width * max(model.loudness, model.peak * 0.8))
                }
            }
        }
        .animation(.linear(duration: 0.07), value: model.level)
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue("\(Int(model.loudness * 100)) percent")
        .help("Microphone level")
    }
}
