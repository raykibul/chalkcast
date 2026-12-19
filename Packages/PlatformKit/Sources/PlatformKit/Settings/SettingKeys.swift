import CoreGraphics
import Foundation

/// Name, default and allowed range of every setting. Names are stored on users' Macs: never rename one.
enum SettingKeys {
    // MARK: Drawing

    static let palette = SettingKey<[SettingsColor]>.json("palette", SettingsStore.defaultPalette) { value in
        SettingsStore.defaultPalette.indices.map { index in
            value.indices.contains(index) && value[index].isValid ? value[index] : SettingsStore.defaultPalette[index]
        }
    }
    static let customColor = SettingKey<SettingsColor>.json(
        "customColor",
        SettingsColor(red: 0.69, green: 0.32, blue: 0.87)
    ) { $0.isValid ? $0 : SettingsColor(red: 0.69, green: 0.32, blue: 0.87) }
    static let colorSelection = SettingKey<ColorSelection>.json("colorSelection", .palette(0)) {
        if case .palette(let slot) = $0, !SettingsStore.defaultPalette.indices.contains(slot) {
            .palette(0)
        } else {
            $0
        }
    }
    static let widthPresets = SettingKey<[Double]>.json("widthPresets", SettingsStore.defaultWidthPresets) { value in
        SettingsStore.defaultWidthPresets.indices.map { index in
            value.indices.contains(index)
                ? value[index].clamped(to: 0.5...100) : SettingsStore.defaultWidthPresets[index]
        }
    }
    static let widthIndex = SettingKey<Int>.plain("widthIndex", 1) { $0.clamped(to: 0...3) }
    static let currentTool = SettingKey<String>.plain("currentTool", "pen")
    static let laserDuration = SettingKey<Double>.plain("laserDuration", 1) { $0.clamped(to: 0.2...10) }
    static let fadePenDuration = SettingKey<Double>.plain("fadePenDuration", 3) { $0.clamped(to: 0.5...60) }
    static let whiteboardColor = SettingKey<String>.plain("whiteboardColor", "white")
    static let whiteboardPattern = SettingKey<String>.plain("whiteboardPattern", "none")

    static let whiteboardIsWindowed = SettingKey<Bool>.plain("whiteboardIsWindowed", false)
    static let whiteboardWindowFrame = SettingKey<CGRect?>.json("whiteboardWindowFrame", nil)

    // MARK: Recording

    static let countdown = SettingKey<CountdownLength>.raw("countdown", .three)
    static let qualityPreset = SettingKey<String>.plain("qualityPreset", "standard")
    static let videoCodec = SettingKey<String>.plain("videoCodec", "hevc")
    static let showsCursor = SettingKey<Bool>.plain("showsCursor", true)
    static let highlightsClicks = SettingKey<Bool>.plain("highlightsClicks", false)
    static let recordsSystemAudio = SettingKey<Bool>.plain("recordsSystemAudio", false)
    static let recordsMicrophone = SettingKey<Bool>.plain("recordsMicrophone", true)
    static let microphoneID = SettingKey<String?>.optional("microphoneID")
    static let timeLimitMinutes = SettingKey<Int?>.optional("timeLimitMinutes") { $0.map { $0.clamped(to: 1...1440) } }
    static let lastRegion = SettingKey<SavedRegion?>.json("lastRegion", nil)
    static let recordingTarget = SettingKey<SavedTarget?>.json("recordingTarget", nil)

    // MARK: Camera bubble

    static let cameraID = SettingKey<String?>.optional("cameraID")
    static let backgroundMode = SettingKey<BackgroundMode>.raw("backgroundMode", .none)
    static let blurStrength = SettingKey<Double>.plain("blurStrength", 0.5) { $0.clamped(to: 0...1) }
    static let backgroundReplacement = SettingKey<BackgroundChoice>.json(
        "backgroundReplacement",
        .color(SettingsColor(red: 0.16, green: 0.32, blue: 0.27))
    )
    static let cameraOutline = SettingKey<String>.plain("cameraOutline", "none")
    static let cameraOutlineColor = SettingKey<SettingsColor>.json(
        "cameraOutlineColor",
        SettingsColor(red: 1, green: 1, blue: 1)
    ) { $0.isValid ? $0 : SettingsColor(red: 1, green: 1, blue: 1) }
    static let bubbleShape = SettingKey<String>.plain("bubbleShape", "circle")
    static let bubbleSize = SettingKey<String>.plain("bubbleSize", "medium")
    static let bubbleCustomHeight = SettingKey<Double?>.optional("bubbleCustomHeight") {
        $0.map { $0.clamped(to: 120...10_000) }
    }
    static let bubblePlacements = SettingKey<[BubblePlacement]>.json("bubblePlacements", []) { value in
        // One per display, and no endless list for somebody who teaches in many rooms.
        var displays: Set<String?> = []
        return value.filter { displays.insert($0.displayUUID).inserted }.prefix(20).map {
            var placement = $0
            // Outside 0 to 1 when most of a bubble with removed background is off the screen.
            placement.center.x = $0.center.x.clamped(to: -1...2)
            placement.center.y = $0.center.y.clamped(to: -1...2)
            placement.customHeight = $0.customHeight.map { $0.clamped(to: 120...10_000) }
            return placement
        }
    }
    static let mirrorsCamera = SettingKey<Bool>.plain("mirrorsCamera", false)
    static let phoneQuarterTurns = SettingKey<Int>.plain("phoneQuarterTurns", 0) { (($0 % 4) + 4) % 4 }
    static let usesHighQualityCamera = SettingKey<Bool>.plain("usesHighQualityCamera", false)

    // MARK: App

    static let libraryFolder = SettingKey<URL>(
        name: "libraryFolder",
        defaultValue: SettingsStore.defaultLibraryFolder,
        decode: {
            ($0 as? String).flatMap { $0.hasPrefix("/") ? URL(filePath: $0, directoryHint: .isDirectory) : nil }
        },
        encode: { $0.path(percentEncoded: false) },
        sanitize: { $0.isFileURL ? $0 : SettingsStore.defaultLibraryFolder }
    )
    static let showsControlBar = SettingKey<Bool>.plain("showsControlBar", true)
    static let copiesNewRecordings = SettingKey<Bool>.plain("copiesNewRecordings", true)
    static let controlBarPosition = SettingKey<WindowPosition?>.json("controlBarPosition", nil) { value in
        value.map {
            WindowPosition(
                displayUUID: $0.displayUUID,
                center: CGPoint(x: $0.center.x.clamped(to: 0...1), y: $0.center.y.clamped(to: 0...1))
            )
        }
    }
    static let librarySort = SettingKey<String>.plain("librarySort", "newestFirst")
    static let showsInDock = SettingKey<Bool>.plain("showsInDock", false)
    static let hasCompletedOnboarding = SettingKey<Bool>.plain("hasCompletedOnboarding", false)
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

extension BinaryFloatingPoint {
    /// Not-a-number counts as the lower bound.
    func clamped(to range: ClosedRange<Self>) -> Self {
        isNaN ? range.lowerBound : min(max(self, range.lowerBound), range.upperBound)
    }
}
