import Foundation
import Observation

/// Every user preference, saved to `UserDefaults` the moment it changes (spec section 10).
///
/// Each property is observed separately, so a view or `withObservationTracking` reacts only to what it reads.
/// Missing or unreadable stored values read as the default, and out-of-range values are moved into range, also when
/// assigned. A value that cannot be stored, such as `CGRect.null`, is ignored. Create one for the whole app: a second store does not see the changes of the first.
///
/// Settings that belong to another module's enum are raw strings; read them with `value(_:default:)`.
/// Shortcuts live in `HotkeyManager` and launch at login in `LaunchAtLogin`.
@MainActor
@Observable
public final class SettingsStore {
    /// Red, yellow, green, blue, black, white: readable on slides as well as on every board color.
    public nonisolated static let defaultPalette = [
        SettingsColor(red: 0.90, green: 0.22, blue: 0.21),
        SettingsColor(red: 0.99, green: 0.85, blue: 0.21),
        SettingsColor(red: 0.26, green: 0.63, blue: 0.28),
        SettingsColor(red: 0.12, green: 0.53, blue: 0.90),
        SettingsColor(red: 0.00, green: 0.00, blue: 0.00),
        SettingsColor(red: 1.00, green: 1.00, blue: 1.00),
    ]
    public nonisolated static let defaultWidthPresets: [Double] = [2, 4, 8, 16]
    public nonisolated static let defaultLibraryFolder = URL.moviesDirectory
        .appending(path: "Chalkcast", directoryHint: .isDirectory)

    @ObservationIgnored private let defaults: UserDefaults
    /// Decoded values, since drawing code reads settings often.
    @ObservationIgnored private var cache: [String: Any] = [:]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The color in use, resolved from `colorSelection`.
    public var currentColor: SettingsColor {
        switch colorSelection {
        case .palette(let slot): palette[slot]
        case .custom: customColor
        }
    }

    /// The line width in use, in points.
    public var currentWidth: Double { widthPresets[widthIndex] }

    /// Reads a raw-string setting as another module's enum, using `fallback` if that enum has no such case:
    /// `settings.value(\.videoCodec, default: VideoCodec.hevc)`.
    public func value<Choice: RawRepresentable>(
        _ setting: KeyPath<SettingsStore, String>,
        default fallback: Choice
    ) -> Choice where Choice.RawValue == String {
        Choice(rawValue: self[keyPath: setting]) ?? fallback
    }

    // MARK: Drawing

    /// The six palette colors, in the order of keys 1–6. Always exactly six.
    public var palette: [SettingsColor] {
        get { read(SettingKeys.palette, \.palette) }
        set { store(newValue, SettingKeys.palette, \.palette) }
    }

    /// The extra color picked with the color picker.
    public var customColor: SettingsColor {
        get { read(SettingKeys.customColor, \.customColor) }
        set { store(newValue, SettingKeys.customColor, \.customColor) }
    }

    /// Which color is in use. See also `currentColor`.
    public var colorSelection: ColorSelection {
        get { read(SettingKeys.colorSelection, \.colorSelection) }
        set { store(newValue, SettingKeys.colorSelection, \.colorSelection) }
    }

    /// The four line widths in points. Always exactly four, each from 0.5 to 100.
    public var widthPresets: [Double] {
        get { read(SettingKeys.widthPresets, \.widthPresets) }
        set { store(newValue, SettingKeys.widthPresets, \.widthPresets) }
    }

    /// Which width preset is in use, 0 to 3; assigning past either end stops there, so `[` and `]` can simply add or
    /// subtract one. See also `currentWidth`.
    public var widthIndex: Int {
        get { read(SettingKeys.widthIndex, \.widthIndex) }
        set { store(newValue, SettingKeys.widthIndex, \.widthIndex) }
    }

    /// Raw value of AnnotationKit's `Tool`.
    public var currentTool: String {
        get { read(SettingKeys.currentTool, \.currentTool) }
        set { store(newValue, SettingKeys.currentTool, \.currentTool) }
    }

    /// Seconds until the laser trail has faded, 0.2 to 10.
    public var laserDuration: Double {
        get { read(SettingKeys.laserDuration, \.laserDuration) }
        set { store(newValue, SettingKeys.laserDuration, \.laserDuration) }
    }

    /// Seconds until a fade pen stroke has disappeared, 0.5 to 60.
    public var fadePenDuration: Double {
        get { read(SettingKeys.fadePenDuration, \.fadePenDuration) }
        set { store(newValue, SettingKeys.fadePenDuration, \.fadePenDuration) }
    }

    /// Raw value of AnnotationKit's board color: white, black or green.
    public var whiteboardColor: String {
        get { read(SettingKeys.whiteboardColor, \.whiteboardColor) }
        set { store(newValue, SettingKeys.whiteboardColor, \.whiteboardColor) }
    }

    /// Raw value of AnnotationKit's board pattern. The default, none, is no such value and means plain.
    public var whiteboardPattern: String {
        get { read(SettingKeys.whiteboardPattern, \.whiteboardPattern) }
        set { store(newValue, SettingKeys.whiteboardPattern, \.whiteboardPattern) }
    }

    /// Whether the whiteboard opens in a window instead of filling the screen.
    public var whiteboardIsWindowed: Bool {
        get { read(SettingKeys.whiteboardIsWindowed, \.whiteboardIsWindowed) }
        set { store(newValue, SettingKeys.whiteboardIsWindowed, \.whiteboardIsWindowed) }
    }

    /// Where the whiteboard window was left, in global AppKit coordinates. May no longer fit any display.
    public var whiteboardWindowFrame: CGRect? {
        get { read(SettingKeys.whiteboardWindowFrame, \.whiteboardWindowFrame) }
        set { store(newValue, SettingKeys.whiteboardWindowFrame, \.whiteboardWindowFrame) }
    }

    // MARK: Recording

    /// Countdown before recording starts.
    public var countdown: CountdownLength {
        get { read(SettingKeys.countdown, \.countdown) }
        set { store(newValue, SettingKeys.countdown, \.countdown) }
    }

    /// Raw value of CaptureKit's `QualityPreset`.
    public var qualityPreset: String {
        get { read(SettingKeys.qualityPreset, \.qualityPreset) }
        set { store(newValue, SettingKeys.qualityPreset, \.qualityPreset) }
    }

    /// Raw value of CaptureKit's `VideoCodec`.
    public var videoCodec: String {
        get { read(SettingKeys.videoCodec, \.videoCodec) }
        set { store(newValue, SettingKeys.videoCodec, \.videoCodec) }
    }

    /// Whether the mouse pointer is recorded.
    public var showsCursor: Bool {
        get { read(SettingKeys.showsCursor, \.showsCursor) }
        set { store(newValue, SettingKeys.showsCursor, \.showsCursor) }
    }

    /// Whether clicks get a highlight ring.
    public var highlightsClicks: Bool {
        get { read(SettingKeys.highlightsClicks, \.highlightsClicks) }
        set { store(newValue, SettingKeys.highlightsClicks, \.highlightsClicks) }
    }

    /// Whether the sound of other apps is recorded.
    public var recordsSystemAudio: Bool {
        get { read(SettingKeys.recordsSystemAudio, \.recordsSystemAudio) }
        set { store(newValue, SettingKeys.recordsSystemAudio, \.recordsSystemAudio) }
    }

    /// Whether the microphone is recorded at all.
    public var recordsMicrophone: Bool {
        get { read(SettingKeys.recordsMicrophone, \.recordsMicrophone) }
        set { store(newValue, SettingKeys.recordsMicrophone, \.recordsMicrophone) }
    }

    /// Unique id of the chosen microphone; nil = system default. The device may be disconnected.
    public var microphoneID: String? {
        get { read(SettingKeys.microphoneID, \.microphoneID) }
        set { store(newValue, SettingKeys.microphoneID, \.microphoneID) }
    }

    /// Stops the recording after this many minutes, 1 to 1440; nil = no limit.
    public var timeLimitMinutes: Int? {
        get { read(SettingKeys.timeLimitMinutes, \.timeLimitMinutes) }
        set { store(newValue, SettingKeys.timeLimitMinutes, \.timeLimitMinutes) }
    }

    /// The region recorded last.
    public var lastRegion: SavedRegion? {
        get { read(SettingKeys.lastRegion, \.lastRegion) }
        set { store(newValue, SettingKeys.lastRegion, \.lastRegion) }
    }

    /// What was chosen to be recorded last; nil = never chosen.
    public var recordingTarget: SavedTarget? {
        get { read(SettingKeys.recordingTarget, \.recordingTarget) }
        set { store(newValue, SettingKeys.recordingTarget, \.recordingTarget) }
    }

    // MARK: Camera bubble

    /// Unique id of the chosen camera; nil = system default. The device may be disconnected.
    public var cameraID: String? {
        get { read(SettingKeys.cameraID, \.cameraID) }
        set { store(newValue, SettingKeys.cameraID, \.cameraID) }
    }

    /// What happens to the teacher's background.
    public var backgroundMode: BackgroundMode {
        get { read(SettingKeys.backgroundMode, \.backgroundMode) }
        set { store(newValue, SettingKeys.backgroundMode, \.backgroundMode) }
    }

    /// Strength for `BackgroundMode.blur`, 0 to 1.
    public var blurStrength: Double {
        get { read(SettingKeys.blurStrength, \.blurStrength) }
        set { store(newValue, SettingKeys.blurStrength, \.blurStrength) }
    }

    /// Picture or color for `BackgroundMode.replace`. Kept while another mode is active.
    public var backgroundReplacement: BackgroundChoice {
        get { read(SettingKeys.backgroundReplacement, \.backgroundReplacement) }
        set { store(newValue, SettingKeys.backgroundReplacement, \.backgroundReplacement) }
    }

    /// Raw value of CameraKit's `PersonOutline.Style`, or "none". Drawn with `BackgroundMode.remove`.
    public var cameraOutline: String {
        get { read(SettingKeys.cameraOutline, \.cameraOutline) }
        set { store(newValue, SettingKeys.cameraOutline, \.cameraOutline) }
    }

    /// Kept while there is no outline.
    public var cameraOutlineColor: SettingsColor {
        get { read(SettingKeys.cameraOutlineColor, \.cameraOutlineColor) }
        set { store(newValue, SettingKeys.cameraOutlineColor, \.cameraOutlineColor) }
    }

    /// Raw value of CameraKit's `BubbleShape`.
    public var bubbleShape: String {
        get { read(SettingKeys.bubbleShape, \.bubbleShape) }
        set { store(newValue, SettingKeys.bubbleShape, \.bubbleShape) }
    }

    /// Raw value of CameraKit's `BubbleSize`.
    public var bubbleSize: String {
        get { read(SettingKeys.bubbleSize, \.bubbleSize) }
        set { store(newValue, SettingKeys.bubbleSize, \.bubbleSize) }
    }

    /// Height in points after resizing freely, at least 120; nil = use `bubbleSize`. Set it to nil when the user picks
    /// a preset. The upper limit depends on the screen, so apply it when showing the bubble.
    public var bubbleCustomHeight: Double? {
        get { read(SettingKeys.bubbleCustomHeight, \.bubbleCustomHeight) }
        set { store(newValue, SettingKeys.bubbleCustomHeight, \.bubbleCustomHeight) }
    }

    /// Where and how large the bubble was left on each display, the display used last first. Empty = the default corner.
    /// At most one per display: assigning an array with several keeps the first.
    public var bubblePlacements: [BubblePlacement] {
        get { read(SettingKeys.bubblePlacements, \.bubblePlacements) }
        set { store(newValue, SettingKeys.bubblePlacements, \.bubblePlacements) }
    }

    /// Whether the bubble is mirrored. Off by default because the bubble is recorded as shown, and mirrored text (a
    /// book held up to the camera) would be unreadable for students.
    public var mirrorsCamera: Bool {
        get { read(SettingKeys.mirrorsCamera, \.mirrorsCamera) }
        set { store(newValue, SettingKeys.mirrorsCamera, \.mirrorsCamera) }
    }

    /// How far the picture of a phone on a USB cable is turned clockwise, 0 to 3 quarters. Going past 3 starts over.
    public var phoneQuarterTurns: Int {
        get { read(SettingKeys.phoneQuarterTurns, \.phoneQuarterTurns) }
        set { store(newValue, SettingKeys.phoneQuarterTurns, \.phoneQuarterTurns) }
    }

    /// Whether the camera delivers a sharper picture and the background is cut away more finely. Off by default because
    /// it is more work for the Mac.
    public var usesHighQualityCamera: Bool {
        get { read(SettingKeys.usesHighQualityCamera, \.usesHighQualityCamera) }
        set { store(newValue, SettingKeys.usesHighQualityCamera, \.usesHighQualityCamera) }
    }

    // MARK: App

    /// Where recordings are saved; by default `~/Movies/Chalkcast`. The folder may not exist (yet).
    public var libraryFolder: URL {
        get { read(SettingKeys.libraryFolder, \.libraryFolder) }
        set { store(newValue, SettingKeys.libraryFolder, \.libraryFolder) }
    }

    /// Whether each new recording is put on the clipboard as a file once it is saved, ready to paste.
    public var copiesNewRecordings: Bool {
        get { read(SettingKeys.copiesNewRecordings, \.copiesNewRecordings) }
        set { store(newValue, SettingKeys.copiesNewRecordings, \.copiesNewRecordings) }
    }

    /// Whether the floating control bar is shown.
    public var showsControlBar: Bool {
        get { read(SettingKeys.showsControlBar, \.showsControlBar) }
        set { store(newValue, SettingKeys.showsControlBar, \.showsControlBar) }
    }

    /// Where the control bar was left; nil = bottom center of the main display.
    public var controlBarPosition: WindowPosition? {
        get { read(SettingKeys.controlBarPosition, \.controlBarPosition) }
        set { store(newValue, SettingKeys.controlBarPosition, \.controlBarPosition) }
    }

    /// Raw value of LibraryKit's `LibrarySort`.
    public var librarySort: String {
        get { read(SettingKeys.librarySort, \.librarySort) }
        set { store(newValue, SettingKeys.librarySort, \.librarySort) }
    }

    /// Whether the app has a Dock icon. The shell applies it with `NSApp.setActivationPolicy`.
    public var showsInDock: Bool {
        get { read(SettingKeys.showsInDock, \.showsInDock) }
        set { store(newValue, SettingKeys.showsInDock, \.showsInDock) }
    }

    /// Whether onboarding was finished.
    public var hasCompletedOnboarding: Bool {
        get { read(SettingKeys.hasCompletedOnboarding, \.hasCompletedOnboarding) }
        set { store(newValue, SettingKeys.hasCompletedOnboarding, \.hasCompletedOnboarding) }
    }

    // MARK: Storage

    private func read<Value>(_ key: SettingKey<Value>, _ property: KeyPath<SettingsStore, Value>) -> Value {
        access(keyPath: property)
        // Two steps: casting a missing entry straight to an optional Value would succeed with nil.
        if let entry = cache[key.name], let cached = entry as? Value { return cached }
        let decoded = defaults.object(forKey: key.name).flatMap(key.decode)
        let value = decoded.map(key.sanitize) ?? key.defaultValue
        cache[key.name] = value
        return value
    }

    private func store<Value>(
        _ newValue: Value,
        _ key: SettingKey<Value>,
        _ property: KeyPath<SettingsStore, Value>
    ) {
        let value = key.sanitize(newValue)
        guard value != read(key, property) else { return }
        let encoded: Any?
        do {
            encoded = try key.encode(value)
        } catch {
            log.error("Ignored a value that cannot be stored for setting \(key.name, privacy: .public)")
            return
        }
        withMutation(keyPath: property) {
            cache[key.name] = value
            if let encoded {
                defaults.set(encoded, forKey: key.name)
            } else {
                defaults.removeObject(forKey: key.name)
            }
        }
    }
}
