# Module contracts

Public surface each package offers to `AppShell`. Names and shapes here are fixed so packages can be built in parallel; add to them freely, but update this file in the same PR when a listed item has to change.

Because feature packages do not import each other, `SettingsStore` keeps other modules' enums as raw values and `AppShell` converts them. Enums that are stored in settings are therefore `String`-backed.

## PlatformKit

```swift
enum Permission: CaseIterable { case screenRecording, camera, microphone }
enum PermissionStatus { case notDetermined, denied, granted }
@MainActor @Observable final class PermissionsManager {
    init(provider: any PermissionProvider = SystemPermissionProvider(), defaults: UserDefaults = .standard)
    func status(for: Permission) -> PermissionStatus
    func refresh()
    func request(_: Permission) async -> PermissionStatus
    func openSystemSettings(for: Permission)
}

enum HotkeyAction: String, CaseIterable { case toggleDraw, toggleRecording, togglePause, toggleCamera, toggleWhiteboard, clearDrawings }
@MainActor final class HotkeyManager { func setHandler(for: HotkeyAction, _: @escaping @MainActor () -> Void) }  // defaults from spec section 8
struct HotkeyRecorderRow: View { init(_: HotkeyAction, manager: HotkeyManager) }   // one settings row

@MainActor @Observable final class SettingsStore { init(defaults: UserDefaults = .standard) }   // typed properties, changes apply live; value(_:default:) reads a raw string as another module's enum
final class DiskSpaceMonitor { static func freeBytes(at: URL) throws -> Int64; func events(for: URL, interval: Duration) -> AsyncStream<DiskSpaceEvent> }
enum DiskSpaceEvent { case low(freeBytes: Int64), critical(freeBytes: Int64), recovered(freeBytes: Int64), volumeMissing }   // critical = stop and save; freeBytes(at:) throws DiskSpaceError.volumeMissing
enum LaunchAtLogin      // SMAppService wrapper
enum Diagnostics { static func report(since: Duration) async -> String }   // text for the "Copy diagnostics" button
```

## AnnotationKit

`Figure`, `StrokePoint` and `Canvas` as in spec 5.1 (`Canvas` is named `CanvasModel` in code, since SwiftUI owns `Canvas`). No AppKit; Core Graphics and Core Text types only.

```swift
enum Tool: String, CaseIterable { case pen, highlighter, fadePen, line, arrow, rect, ellipse, diamond, text, laser, eraser, select }
protocol CanvasCommand: Sendable            // apply / revert
@MainActor @Observable final class CanvasDocument { var canvas: CanvasModel { get }; func perform(_: any CanvasCommand); func undo(); func redo(); var canUndo: Bool; var canRedo: Bool; var revision: Int }
@MainActor final class ToolController       // pointer down/moved/up + modifiers -> live figure, commands, selection; text editing begin/commit
struct StrokeSmoother; struct StrokeOutline // lazy brush + pressure-aware outline
enum HitTester
struct BoardBackground; @MainActor @Observable final class WhiteboardDocument  // color, grid/lines/dots, pages
```

## AnnotationRender

```swift
protocol CanvasRenderer                     // committed layer + live layer (spec 5.4)
final class CoreGraphicsCanvasRenderer, MetalCanvasRenderer
final class CanvasLayerView: NSView         // hosts the CAMetalLayer, owns the display link, runs only while something animates
```

## CaptureKit

```swift
enum QualityPreset: String, CaseIterable { case small, standard, smooth, native }
enum VideoCodec: String, CaseIterable { case hevc, h264 }
enum CaptureTarget: Sendable { case display(CGDirectDisplayID), window(CGWindowID), region(CGDirectDisplayID, CGRect), camera }   // camera needs a source of the app
struct RecordingConfiguration: Sendable     // target, preset, codec, mic on/off, mic device id?, system audio, cursor, excluded window ids, output folder, title
protocol CaptureSource: Sendable            // real: ScreenCaptureSource (SCStream), MicrophoneCaptureSource (sound only); tests: SyntheticCaptureSource
actor RecordingSession {
    init(configuration: RecordingConfiguration, source: any CaptureSource)
    nonisolated var events: AsyncStream<RecordingEvent> { get }   // level, duration, warning, window(WindowPlace), finishing(error), stopped(error)
    func prepare() async throws             // stream runs, frames dropped
    func beginWriting() async throws
    func pause() async; func resume() async
    func stop() async throws -> FinishedRecording   // MP4, microphone and system sound mixed into one track
    func cancel() async
    func updateVisibleWindows(_: [CGWindowID]) async throws   // the app's own windows in the video; all its others stay out
    func useMicrophone(_ id: String?) async throws   // another microphone, nil = system default; needs a microphone track
    func setMicrophoneMuted(_: Bool)                 // records silence, without a warning
    var statistics: RecordingStatistics { get }   // frames written, dropped, repeated
}
enum RecordingError                         // thrown by the session and carried by stopped(error)
enum ShareableContent                       // list displays and windows
enum MicrophoneDevices
enum MicrophoneLevels                       // live(of:) turns the microphone on while somebody listens; synthetic()
struct WindowPlace                          // where the recorded window is, and whether it can be seen
// A window is recorded from the picture of its display, with a filter for it and the visible windows only. The stream
// follows it; the video keeps its size. Hidden: the last picture stays. Closed: stopped(.targetUnavailable).
// Following is tried again while it fails; after a second warning(.windowNotFollowed), then warning(.windowFollowed).
enum RecordingRecovery                      // list and recover .inprogress/ files; removeLeftovers(in:) at launch
enum Screenshotter
```

## CameraKit

```swift
enum BackgroundEffect: Sendable, Equatable { case none, blur(strength: Double), remove, replace(BackgroundReplacement) }
struct PersonOutline: Sendable, Equatable   // line or glow with a color; CameraPipeline.outline, drawn with .remove only
enum BubbleShape: String { case circle, roundedRect }
enum BubbleSize: String { case small, medium, large, extraLarge }
struct BubbleGeometry                       // snap, clamp, resize math; BubbleScreen.reservedBottom stays free at the corners
enum CameraDevices                          // includePhones() also lists iPhones on a USB cable (kind .phone)
struct PhoneFraming                         // turn and 16:9 cut for .phone, set as CameraPipeline.phoneFraming
enum CameraResolution { case hd720, hd1080 } // high quality = hd1080 + CameraPipeline.maskInterval .everyFrame + hasFineEdges
protocol CameraFrameSource: Sendable        // real: CaptureSessionFrameSource; tests: SyntheticFrameSource
final class CameraPipeline                  // source -> mask -> composite -> consumer, off the main thread
final class CameraBubbleView: NSView        // CAMetalLayer, shape mask; isVisible(at:) for letting clicks through
```

## LibraryKit

```swift
@Model final class RecordingItem
@MainActor @Observable final class LibraryStore {
    init(folder: URL, storeURL: URL?, thumbnailFolder: URL) throws   // nil storeURL = in memory
    var recordings: [RecordingItem] { get }; func items(matching: String, sortedBy: LibrarySort) -> [RecordingItem]
    func add(_: URL, date: Date?) async throws -> RecordingItem      // file stays where it is; title comes from its name
    func rename(_: RecordingItem, to: String) throws; func delete(_: RecordingItem) throws   // delete = Trash
    func trim(_: RecordingItem, keeping: CMTimeRange, method: TrimMethod, progress:) async throws -> TrimResult   // in place
    func thumbnail(for: RecordingItem) async throws -> URL
    func rescan() async throws -> RescanSummary; func changeFolder(to: URL) async throws -> RescanSummary
}
enum ThumbnailGenerator
enum Trimmer                                // plan(for:keeping:method:) tells the real range; .passthrough starts on a keyframe, .reencode is exact
enum Exporter; enum ExportPreset: String, CaseIterable { case original, hd1080 = "1080p", hd720 = "720p" }
enum RecordingFileName                      // "YYYY-MM-DD HH.mm – <title>.mp4"
enum LibraryError: LocalizedError
```

## StudioKit

Editing after recording: clips of movies and pictures one after the other, played and saved as a new movie. Times are
`TimeInterval` seconds; only `StudioRenderer` touches AVFoundation.

```swift
struct StudioClip: Identifiable, Equatable, Sendable    // .movie(url:title:duration:), .image(url:title:duration:); split(at:), showing(for:), trimmed(from:to:)
struct StudioTimeline: Equatable, Sendable              // clips, duration, position(at:), split(at:), insert(_:at:), remove(_:), move(_:by:), update(_:)
@MainActor @Observable final class StudioClipboard     // shared by all studio windows
@MainActor @Observable final class StudioDocument {    // timeline, selection, playhead, undo and redo of every edit
    init(timeline: StudioTimeline, clipboard: StudioClipboard)
    func splitAtPlayhead(); func cutSelection(); func copySelection(); func paste(); func insert(_: [StudioClip])
    func deleteSelection(); func moveSelection(by: Int); func setDuration(of:to:); func trim(_:from:to:)
    func undo(); func redo(); var hasUnsavedChanges: Bool; func markSaved(); var revision: Int
}
@MainActor final class StudioRenderer {               // pictures become short still movies in its cache folder
    init(cacheFolder: URL)
    func preview(_: StudioTimeline) async throws -> StudioRender   // composition + video composition for AVPlayer
    func save(_: StudioTimeline, to: URL) async throws             // MP4, appears only when complete
    func removeCache()
}
enum StudioError: LocalizedError
```

## AppShell

Shared pieces that every feature in `AppShell` uses:

- Quit only with `AppServices.quit()`, never with `NSApp.terminate`, which can hang or cut off saving. Finish work in `FeatureCoordinator.prepareToQuit()`, where a question may be asked, since `uncoverWindows()` was called before. If a later feature then keeps the app running, `quitWasRefused()` is called. While recording, quitting first asks, before anything is prepared (`QuitController.mayStart`); when macOS logs out, restarts or shuts down, nothing is asked and the recording is saved. `quit(reopening:)` opens the app again, and is forgotten when the quit does not happen.
- Never call `runModal()` from a `Task` or `DispatchQueue.main`: it blocks the main queue, so `quit()` cannot finish until the dialog is answered. Use `beginSheetModal(for:)` or `begin`, or, if it has to be modal, start it with `RunLoop.main.perform`. Wrap a sheet in `services.questions.begin(on:)` and `end(on:)`: that brings its window to the front, and again when the user chooses Quit once more.
- `NSWindow.Level.drawingOverlay < .whiteboard < .cameraBubble < .controlBar < .controlBarPopup`.
- In the control bar use `ControlBarButton`, and `.controlBarPopup(isPresented:content:)` instead of menus and popovers, which take the keyboard from the canvas. Each feature's controls view should return its buttons without a container, or nothing.
- Call `AnnotationCoordinator.uncoverWindows()` before showing a dialog or an ordinary window. It ends draw mode, in which the overlay catches every click, and hides a full-screen whiteboard, which would cover the window. Drawings and pages are kept.
- `LibraryCoordinator.recordingFinished(at:)` adds a finished file and opens its review window; `showLibrary()` opens the library.
- `observeChanges(of:_:then:)` runs code again whenever observed state changes.
- `AppServices.updates`: `isAvailable`, `checkForUpdates()` and `aboutWindow`. Sparkle is linked only to the app target, which hands it over as an `AppUpdater` (`App/main.swift`). Without a feed and in a sandbox there is no updater and no menu item; while recording it does nothing.
- Recordings and screenshots leave out every window of Chalkcast, also menus, tooltips and whatever opens later. Windows that viewers should see have to be listed: call `AppServices.recordedWindows.add(_:)` as soon as the window exists, also while recording. They are the drawing overlay, the whiteboard, the camera bubble and the click rings. A window leaves the list when it closes, so add it again after `close()`.
- `RecordingCoordinator`: `toggle()`, `stopRecording()`, `isRecording`, `folder` (where recordings go). It calls `LibraryCoordinator.recordingFinished(at:)` with every new file, also recovered ones, but not when the app is quitting.
- `RecordingCoordinator.recordedArea` is what viewers see, from the start of a recording to its end, and nil for a recording of the camera: the bubble is hidden then, and the whiteboard opens where the pointer is. It is handed to `BubbleWindowController.stay(in:)` and `AnnotationCoordinator.setRecordedArea(_:)`, which keep the bubble inside it and open the whiteboard there. Afterwards `AnnotationCoordinator.putAway()` hides drawings and board without deleting anything.
- While a review window is open the camera is off: `CameraCoordinator.stepAside()` and `comeBack()`. The same goes for studio windows.
- `LibraryCoordinator.openStudio(_:)` opens a studio window with a recording on its timeline; `ReviewController.openStudio()` settles title and trim first. Saving in the studio adds a new recording through `recordingFinished(at:)`; the recordings used stay as they are.
- The bottom 64 points of a display (`ControlBarController.reservedHeight`) belong to the control bar; the bubble's bottom corners are above them.
- Never write a shortcut into a text. Use `HotkeyManager.shortcutDescription(for:)`. If macOS uses it as well, `alternativeDescription(for:)` and `useAlternative(for:)` offer another one.
- With the target `.camera`, `CameraCaptureSource` records `CameraPipeline` frames and `MicrophoneCaptureSource`, both on the Mac's host clock. Whoever needs the whole camera picture calls `CameraCoordinator.beginFullFrame()` and later `endFullFrame(_:)`: the camera runs, the bubble hides, and a removed background is replaced.
- A coordinator must not hold `unowned` services in work that can outlive them, such as tasks and windows. Keep the objects that the work needs, and `weak` services for the rest.
- `OnboardingController.ask(for:)` is the one way to ask macOS for a permission; call it only when a button was pressed. `quitAndReopen()` saves a running recording and keeps the launch options.
- In a sandbox nothing is granted until `PermissionsManager.request(_:)` is called, which then grants without asking macOS. Only with `--real-screen` is the status of screen recording the real one.
- `AppServices.camera`: `toggle()`, `isOn`, `status`, and `pipeline` for other consumers of the camera picture. In a sandbox, setting `cameraID` to `"photo"` shows a photo of a person, which the background effects need.
- `open -n <app> --args --sandbox <folder> --self-test <output folder>` makes the app test itself and quit. Each feature implements `FeatureCoordinator.selfTest(_:)` with `check`, `snapshot` and `save`. `report.json` lists every check; it is complete when `isComplete` is true. Use `skip` for a step that cannot run, for example because macOS did not activate the app; it is listed under `skipped` and never counts as passed. Each feature has 120 s; after that the app ends itself.
