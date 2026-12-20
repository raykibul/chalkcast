# Chalkcast — Technical Specification

| | |
|---|---|
| **Product** | Chalkcast (working name) |
| **Document** | Technical specification, v0.1 (draft) |
| **Platform** | macOS 15 Sequoia and later, Apple silicon and Intel |
| **Language / UI** | Swift 6, AppKit (overlay, capture windows) + SwiftUI (settings, library, panels) |
| **Status** | Draft for review |
| **Based on** | Ideas from [DrawPen](https://github.com/DmytroVasin/DrawPen) (MIT). No code is reused; it is a native rewrite. |

---

## 1. Overview

Chalkcast is a native macOS app for teachers and trainers to **record lessons**. The teacher draws on top of any app, talks over it, and appears in a small webcam bubble with the background removed. The result is an MP4 file ready to upload to an LMS, YouTube, Google Drive or a messaging group.

It combines three things that today need two or three separate tools:

1. **Screen annotation**: pen, highlighter, shapes, text, laser pointer, whiteboard, drawn directly over the screen.
2. **Screen recording**: full screen, window or region, with microphone and system audio.
3. **Presenter camera**: a draggable webcam bubble with real-time background blur or removal.

### 1.1 Goals

- Recording a 60-minute lesson on a MacBook Air must stay smooth, quiet and cool.
- From launch to "recording" in **one shortcut** and a 3-second countdown.
- Everything the viewer sees (drawings, bubble, cursor) is exactly what the teacher sees on screen.
- Recordings are never lost: a crash or power loss leaves a playable file.
- Works fully offline. No account needed.

### 1.2 Non-goals (v1)

- Windows or Linux versions.
- Cloud hosting, share links, viewer analytics (the "Loom link" part).
- A full video editor. v1 has trim, and a studio for cutting and arranging clips (L8).
- Live streaming or video calls.
- iPad companion app.

### 1.3 Target users

| Persona | Need |
|---|---|
| School teacher | Record homework explanations, flipped-classroom videos, short clips for parents |
| University lecturer | Record 30–90 min lectures over slides, with handwriting for math and diagrams |
| Online tutor / course creator | Polished recordings with camera, for paid courses |
| Corporate trainer | Software walkthroughs with annotations |

---

## 2. Feature specification

Priority: **P0** = required for v1, **P1** = v1 if time allows, **P2** = later.

### 2.1 Annotation (drawing over the screen)

| ID | Feature | Priority | Notes |
|---|---|---|---|
| A1 | Pen (smooth freehand) | P0 | Pressure-sensitive with a drawing tablet; constant width with mouse/trackpad |
| A2 | Highlighter | P0 | Semi-transparent, multiply blend, straight-line with Shift |
| A3 | Shapes: line, arrow, rectangle, ellipse, diamond | P0 | Shift = constrain (square, circle, 45° angles) |
| A4 | Text | P0 | Click to type; font size follows the width setting |
| A5 | Laser pointer | P0 | Glowing trail that fades after N ms (configurable) |
| A6 | Fade pen | P1 | Strokes disappear after N ms; good for "pointing while talking" |
| A7 | Eraser | P0 | Stroke eraser (removes whole strokes it touches) |
| A8 | Select, move, resize, delete figures | P1 | Shapes and text; strokes move only |
| A9 | Undo / redo | P0 | All actions including move, resize and style changes; history limit 500 steps |
| A10 | Colors: 6-slot palette + custom | P0 | Number keys switch color |
| A11 | Widths: 4 presets | P0 | |
| A12 | Whiteboard / blackboard | P0 | Full-screen or windowed board, white, black or green "chalkboard", with optional grid or lines |
| A13 | Multiple whiteboard pages | P1 | Next/previous page; each page keeps its drawings |
| A14 | Click-through "pointer mode" | P0 | Drawings stay visible but mouse controls the apps underneath |
| A15 | Clear all | P0 | Undoable |
| A16 | Spotlight / zoom | P2 | Dim everything except a circle around the cursor; magnifier |
| A17 | Stamps (numbered markers 1, 2, 3...) | P2 | |

### 2.2 Recording

| ID | Feature | Priority | Notes |
|---|---|---|---|
| R1 | Capture full display | P0 | Any connected display |
| R2 | Capture single window | P0 | Follows the window when it moves |
| R3 | Capture region | P1 | Drag a rectangle; remembers the last region |
| R4 | Microphone audio | P0 | Device picker; live level meter before and during recording |
| R5 | System audio | P0 | Off by default; Chalkcast's own sounds are excluded |
| R6 | 3-2-1 countdown | P0 | Skippable; length configurable (0, 3, 5 s) |
| R7 | Pause / resume | P0 | Produces a single continuous file |
| R8 | Stop and save | P0 | Saves to the library folder; opens the review window; puts the file on the clipboard (setting, on by default), again under its new name after a rename unless something else was copied since |
| R9 | Cancel / discard | P0 | With confirmation |
| R10 | Restart (discard and start again) | P1 | |
| R11 | Show/hide cursor; click highlight rings | P1 | |
| R12 | Keystroke overlay (shows pressed shortcuts) | P2 | Useful for software tutorials |
| R13 | Quality presets: 720p, 1080p, native; 30 or 60 fps | P0 | Default 1080p30 |
| R14 | Recording timer and optional time limit | P1 | |
| R15 | Low-disk-space warning and safe auto-stop | P0 | |
| R16 | Crash-safe recording | P0 | See section 6.6 |

### 2.3 Presenter camera (webcam bubble)

| ID | Feature | Priority | Notes |
|---|---|---|---|
| C1 | Webcam bubble, always on top | P0 | Draggable; snaps to screen corners |
| C2 | Shapes: circle, rounded rectangle | P0 | |
| C3 | Sizes: S, M, L, XL + free resize | P0 | |
| C4 | Background blur | P0 | Adjustable strength |
| C5 | Background removal (transparent) | P0 | Only the person is shown over the screen content |
| C6 | Background replacement (image or solid color) | P1 | Includes a few built-in classroom backgrounds |
| C7 | Mirror toggle | P0 | |
| C8 | Camera picker (built-in, external, Continuity Camera) | P0 | |
| C9 | Camera-only recording mode | P1 | Full-frame camera, no screen |
| C10 | Hide bubble during recording with a shortcut | P1 | |
| C11 | Edge smoothing and light correction | P2 | |
| C12 | Outline around the person when the background is removed | P1 | Line or glow, in six colors; off by default |
| C13 | High quality switch: sharper picture, finer edges at hair | P1 | Off by default because it uses more power |
| C14 | iPhone on a USB cable as camera, without an Apple Account | P1 | Shows the phone's Camera app, see 7.4 |

### 2.4 Library and review

| ID | Feature | Priority | Notes |
|---|---|---|---|
| L1 | Review window after each recording | P0 | Play, rename, trim start/end, save, delete |
| L2 | Trim without re-encoding | P0 | Passthrough export when possible |
| L3 | Library window: list of recordings with thumbnails | P1 | Sort by date, search by title |
| L4 | Reveal in Finder, copy file, share sheet | P0 | macOS share sheet covers AirDrop, Mail, Messages |
| L5 | Export presets: original, 1080p, 720p "small for messaging" | P1 | |
| L6 | On-device transcript and captions (SRT/VTT) | P2 | See section 6.9 |
| L7 | Chapters from transcript | P2 | |
| L8 | Studio: split, cut, copy, paste and move clips, add other videos and pictures, preview, save as a new recording | P1 | One track; transitions, overlays and a separate camera track come later |

### 2.5 App shell

| ID | Feature | Priority | Notes |
|---|---|---|---|
| S1 | Menu bar app (no Dock icon by default) | P0 | Option to show in Dock |
| S2 | Floating control bar | P0 | Tools, colors, record button, timer; draggable; hidden from the recording |
| S3 | Global shortcuts, user-configurable | P0 | See section 8 |
| S4 | Settings window | P0 | |
| S5 | Onboarding and permission setup | P0 | Step-by-step for Screen Recording, Camera, Microphone |
| S6 | Launch at login | P1 | |
| S7 | Auto-update | P0 | Direct-download builds only |
| S8 | Multi-monitor support | P0 | Draw and record on any display |

---

## 3. System architecture

### 3.1 High-level diagram

```
┌──────────────────────────── Chalkcast.app ────────────────────────────┐
│                                                                        │
│  UI layer (main thread)                                                │
│  ┌────────────┐ ┌──────────────┐ ┌─────────────┐ ┌──────────────────┐  │
│  │ Menu bar   │ │ Control bar  │ │ Overlay     │ │ Camera bubble    │  │
│  │ (SwiftUI   │ │ (NSPanel +   │ │ windows,    │ │ window           │  │
│  │ MenuBarEx.)│ │ SwiftUI)     │ │ one per     │ │ (NSPanel +       │  │
│  └────────────┘ └──────────────┘ │ display     │ │ Metal layer)     │  │
│  ┌────────────┐ ┌──────────────┐ │ (AppKit +   │ └────────▲─────────┘  │
│  │ Settings   │ │ Library /    │ │ Metal)      │          │            │
│  │ (SwiftUI)  │ │ Review       │ └──────▲──────┘          │            │
│  └────────────┘ └──────────────┘        │                 │            │
│                                         │                 │            │
│  Core services                          │                 │            │
│  ┌──────────────────┐  ┌────────────────┴───┐  ┌──────────┴─────────┐  │
│  │ AppState         │  │ AnnotationEngine   │  │ CameraPipeline     │  │
│  │ (@Observable,    │  │ document model,    │  │ AVCaptureSession → │  │
│  │ mode machine)    │  │ undo, hit-testing  │  │ Vision mask →      │  │
│  └──────────────────┘  └────────────────────┘  │ Core Image → Metal │  │
│  ┌──────────────────┐  ┌────────────────────┐  └────────────────────┘  │
│  │ RecordingSession │  │ PermissionsManager │                          │
│  │ (actor)          │  │ HotkeyManager      │                          │
│  │ SCStream →       │  │ SettingsStore      │                          │
│  │ AVAssetWriter    │  │ Library (SwiftData)│                          │
│  └──────────────────┘  └────────────────────┘                          │
└────────────────────────────────────────────────────────────────────────┘
         │ ScreenCaptureKit      │ AVFoundation        │ Vision / CoreML
         ▼                       ▼                     ▼
   macOS window server     Camera, microphone     Apple Neural Engine
```

### 3.2 Key design decision: "what you see is what you record"

The drawing overlay and the camera bubble are **real on-screen windows**. ScreenCaptureKit records the display, so drawings and the bubble appear in the video automatically, exactly as the teacher sees them. There is no separate compositing step.

Windows that must **not** appear in the video (control bar, countdown, recording timer, settings, menus) are listed in the capture filter's excluded windows (`SCContentFilter(display:excludingWindows:)`).

**Why**: one pipeline, one encoder, zero sync problems between screen, drawings and camera, and the lowest possible CPU/GPU cost.

**Trade-off**: the camera is "burned into" the video and can't be moved after recording. Recording a separate camera track for later editing is a P2 feature (section 6.10).

### 3.3 Modules (Swift packages inside one Xcode workspace)

| Module | Responsibility | Depends on |
|---|---|---|
| `AppShell` | App lifecycle, menu bar, windows, mode state machine, onboarding | all below |
| `AnnotationKit` | Figure model, tools, undo/redo, hit-testing, stroke smoothing | — |
| `AnnotationRender` | Metal (and Core Graphics fallback) rendering of figures | `AnnotationKit` |
| `CaptureKit` | ScreenCaptureKit stream, content filters, audio, writer | — |
| `CameraKit` | Camera session, person segmentation, compositing, bubble rendering | — |
| `LibraryKit` | Recording metadata (SwiftData), thumbnails, trim/export | — |
| `PlatformKit` | Permissions, global hotkeys, settings store, logging, disk checks | — |

Rules: feature modules don't import each other; only `AppShell` wires them together. All modules except `AppShell` and the renderers have unit tests.

### 3.4 Concurrency model

- Swift 6 strict concurrency enabled from day one.
- UI and window management: `@MainActor`.
- `RecordingSession`: an `actor` that owns the stream and the asset writer.
- Sample-buffer callbacks run on dedicated serial `DispatchQueue`s (one for video, one for audio, one for mic) handed to `SCStream.addStreamOutput(_:type:sampleHandlerQueue:)`.
- Camera frames: a dedicated serial queue; segmentation runs on that queue, and the latest composited frame is handed to the bubble's Metal layer with no main-thread hops.
- No work on the main thread in any per-frame path.

---

## 4. App modes (state machine)

```
                ┌─────────── shortcut / menu ───────────┐
                ▼                                       │
   ┌──────────┐  draw shortcut  ┌──────────┐  pointer   ┌───────────┐
   │  Idle    │ ──────────────▶ │  Draw    │ ─────────▶ │  Pointer  │
   │ (hidden) │ ◀────────────── │          │ ◀───────── │ (click-   │
   └──────────┘  Esc / hide     └──────────┘   draw     │  through) │
                                                        └───────────┘
```

Recording is a **separate, parallel** state. It can run in any annotation mode:

```
 NotRecording ─start─▶ Preparing ─ready─▶ Countdown ─0─▶ Recording ⇄ Paused
       ▲                  │                   │             │
       │                  └──── error ────────┴── cancel ───┤
       │                                                    │ stop
       └──────────────── Finalizing ◀───────────────────────┘
                              │
                              ▼
                          Review window
```

| State | Description |
|---|---|
| Preparing | Check permissions and disk space, build the content filter, start the stream (without writing) |
| Countdown | Stream running, frames dropped; countdown window excluded from capture |
| Recording | Frames appended to the writer |
| Paused | Frames dropped; timestamps offset on resume so the file has no gap |
| Finalizing | `finishWriting`, remux to MP4, generate thumbnail, insert into library |

---

## 5. Annotation engine

### 5.1 Document model

```swift
struct Figure: Identifiable, Codable, Sendable {
    let id: UUID
    var kind: Kind               // .stroke, .highlighter, .line, .arrow, .rect, .ellipse, .diamond, .text, .laser
    var style: Style             // color, width, opacity, dash, fill
    var points: [StrokePoint]    // for strokes; 2 points for shapes
    var text: String?
    var transform: CGAffineTransform
    var createdAt: TimeInterval  // used by fade pen and laser
}

struct StrokePoint: Codable, Sendable {
    var location: CGPoint        // in overlay window coordinates (points, not pixels)
    var pressure: Float          // 0...1; 1 for mouse/trackpad
    var timestamp: TimeInterval
}

struct Canvas: Sendable {        // one per display, plus one per whiteboard page
    var figures: [Figure]        // z-order = array order
}
```

### 5.2 Undo / redo

- Command pattern: every user action is a `CanvasCommand` with `apply` and `revert` (add, remove, move, resize, restyle, edit text, clear).
- Removal stores the original index, so undo restores z-order.
- Figures are value types, so the undo history can't be changed by later edits.
- History capped at 500 commands per canvas.

### 5.3 Input

- Overlay `NSView` subclass handling `mouseDown/Dragged/Up`, `tabletPoint`, `pressure` events.
- Pressure from `NSEvent.pressure` for tablets (Wacom, XP-Pen, Huion) and Apple Pencil through Sidecar.
- Smoothing: a "lazy brush" filter on raw points, then a pressure-aware outline (Catmull-Rom / perfect-freehand style algorithm, implemented in Swift).
- Shift: straight line from the anchor point for pen/highlighter; constrained angles and proportions for shapes.

### 5.4 Rendering

- Each overlay window hosts a `CAMetalLayer`.
- **Two layers of content**:
  1. *Committed layer*: finished figures, rendered once into an offscreen texture. Re-rendered only when figures change (add, undo, move, clear).
  2. *Live layer*: the stroke being drawn, laser trails and selection handles, rendered every frame.
- A frame = committed texture + live layer. Cost per frame doesn't grow with the number of figures on screen.
- Stroke outlines are tessellated once when committed and cached as vertex buffers.
- Text uses Core Text, rendered into a texture once per edit.
- Display link: `CADisplayLink` from the view (`NSView.displayLink(target:selector:)`), runs only while something animates (live stroke, laser fading); idle = 0% GPU.
- Fallback: a Core Graphics renderer with the same two-layer idea, for debugging and older GPUs.

### 5.5 Overlay windows

- One borderless `NSPanel` per display, `nonactivatingPanel` style, transparent background.
- Window level: above normal windows and full-screen apps (`.screenSaver` level), with collection behavior `[.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`.
- Pointer mode: `ignoresMouseEvents = true` (drawings stay visible, clicks go through).
- Recreated on display connect/disconnect and resolution change; drawings stay attached to their display by ID and are **never lost** on these events.

### 5.6 Hit-testing

- Each figure caches its bounding box; the eraser and selection check boxes first and only test points for candidates.
- Stroke hit-test: distance from segment ≤ (stroke width / 2 + tolerance).

---

## 6. Recording pipeline

### 6.1 Capture

- `SCShareableContent.current` to list displays and windows.
- Content filter:
  - Display: `SCContentFilter(display:excludingWindows:)` with Chalkcast's own UI windows excluded (control bar, countdown, timer, settings, library, notifications).
  - Window: `SCContentFilter(desktopIndependentWindow:)` for single-window mode.
  - Region: display filter + `SCStreamConfiguration.sourceRect`.
- `SCStreamConfiguration`:
  - `width`/`height` from the quality preset, aspect ratio preserved.
  - `minimumFrameInterval = CMTime(value: 1, timescale: 30)` (or 60).
  - `pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (what the H.264/HEVC encoder wants; no conversion).
  - `showsCursor` from settings.
  - `queueDepth = 6`.
  - `capturesAudio` = system audio toggle, `excludesCurrentProcessAudio = true`.
  - `captureMicrophone = true`, `microphoneCaptureDeviceID` = selected mic (macOS 15).
- Outputs: `.screen`, `.audio`, `.microphone` handled by `RecordingSession`.

### 6.2 Encoding and file writing

- `AVAssetWriter` with:
  - Video input: HEVC (default, smaller files) or H.264 (setting: "maximum compatibility"). Hardware encoder via VideoToolbox. Average bitrate by preset (table below). `expectsMediaDataInRealTime = true`.
  - Audio input 1: microphone, AAC-LC, 48 kHz, mono, 128 kbps.
  - Audio input 2: system audio, AAC-LC, 48 kHz, stereo, 160 kbps (only when enabled).
- `SCRecordingOutput` (macOS 15) was considered. `AVAssetWriter` is used instead because it gives control over pause/resume, separate audio tracks and crash-safe fragments.

| Preset | Resolution | FPS | HEVC bitrate | H.264 bitrate | ≈ size / hour (HEVC) |
|---|---|---|---|---|---|
| Small | 1280×720 | 30 | 2 Mbps | 3.5 Mbps | ≈ 0.9 GB |
| Standard (default) | 1920×1080 | 30 | 4 Mbps | 7 Mbps | ≈ 1.8 GB |
| Smooth | 1920×1080 | 60 | 6 Mbps | 10 Mbps | ≈ 2.7 GB |
| Native | display native | 30 | 8 Mbps | 14 Mbps | ≈ 3.6 GB |

Bitrates are starting points, to be tuned with real lesson content (slides + handwriting compress very well).

### 6.3 Timing and sync

- All three outputs are stamped with the same host clock by ScreenCaptureKit; the writer session starts at the first video frame's presentation time.
- Audio buffers earlier than the session start are dropped.
- Pause: record the pause start time; on resume, add the pause duration to an offset and subtract it from all later sample timestamps (`CMSampleBufferCreateCopyWithNewTiming`).
- Screen content often doesn't change (static slide). ScreenCaptureKit then delivers frames with status `.idle`; these are skipped, and the encoder repeats the last frame, which keeps files small.

### 6.4 Audio

- Mic device list from `AVCaptureDevice.DiscoverySession` (audio).
- Live level meter computed from mic sample buffers (RMS, peak), shown in the control bar.
- Voice clarity: macOS's system "Voice Isolation" mic mode is the best noise removal available. The app can't force it, but it shows the current mode (`AVCaptureDevice.activeMicrophoneMode`) and a button that opens the system picker (`AVCaptureDevice.showSystemUserInterface(.microphoneModes)`).
- "Mic muted / no signal for 10 seconds" warning during recording.

### 6.5 Output files

- During recording: `.mov` in the library's `.inprogress/` folder, written with `movieFragmentInterval = 2 s`.
- After stop: remux to `.mp4` (passthrough, no re-encode) for compatibility with LMSs and messaging apps, then move to the library folder.
- File name: `YYYY-MM-DD HH.mm – <title>.mp4`; default title "Lesson".
- Default library folder: `~/Movies/Chalkcast/`; changeable in Settings.

### 6.6 Crash safety

- Movie fragments every 2 seconds mean the in-progress `.mov` is playable up to the last fragment even if the app crashes or the Mac loses power.
- On next launch, any file in `.inprogress/` is offered for recovery: "A recording was interrupted. Recover it?" → remux and add to the library.
- Disk space checked before starting (need at least 2 GB free) and every 30 seconds during recording. Below 500 MB: warning. Below 200 MB: stop and save automatically.

### 6.7 Error handling

| Error | Behavior |
|---|---|
| Screen Recording permission missing | Don't start; show onboarding step with "Open System Settings" |
| Stream stops (`stream(_:didStopWithError:)`) e.g. display unplugged | Finalize what was recorded, notify the user, keep the file |
| Writer fails (disk error) | Stop, keep the fragments, offer recovery |
| Mic disconnected mid-recording | Keep recording video; show warning; switch to default mic if available |
| Camera disconnected | Hide bubble; recording continues |

### 6.8 Screenshots (P1)

`SCScreenshotManager.captureImage(contentFilter:configuration:)` with the same exclusion filter, saved as PNG and copied to the clipboard. Taken from the menu bar menu or the control bar button beside the record button, with the macOS screenshot sound (silent when interface sound effects are off).

### 6.9 Transcripts and captions (P2)

- On-device speech recognition from the mic track after recording (Apple Speech framework; the newer `SpeechAnalyzer` API where available).
- Output: SRT and VTT files next to the video, and a searchable transcript in the library.
- Languages: whatever the system supports on-device; no audio leaves the Mac.

### 6.10 Separate camera track (P2)

Record the camera (with background already removed, as HEVC with alpha) as a second file, so a later editor can move, resize or hide the bubble after recording.

---

## 7. Camera and background removal

### 7.1 Pipeline

```
AVCaptureSession (720p, or 1080p with high quality; 30 fps, BGRA)
   │  AVCaptureVideoDataOutput (alwaysDiscardsLateVideoFrames = true)
   ▼
VNGeneratePersonSegmentationRequest  ── mask (8-bit, 1 channel)
   │
   ▼
Core Image compositing (CIContext backed by Metal, created once)
   • Blur:     CIMaskedVariableBlur / CIGaussianBlur on background, blend with mask
   • Remove:   CIBlendWithMask over transparent background
   • Replace:  CIBlendWithMask over chosen image
   • Edge:     mask feathering (small Gaussian blur on mask) + temporal smoothing
   ▼
Bubble shape mask (circle / rounded rect) → CAMetalLayer in the bubble window
```

### 7.2 Segmentation settings

| Setting | Value | Reason |
|---|---|---|
| Quality level | `.balanced` (default), `.fast` on battery saver, `.accurate` never for live | `.accurate` is too slow for 30 fps live video |
| Mask format | `kCVPixelFormatType_OneComponent8` | Smallest, fastest |
| Request reuse | One request object reused for every frame | Avoids per-frame setup cost |
| Temporal smoothing | Blend current mask with previous (e.g. 0.7 / 0.3) | Reduces flicker at hair and shoulders |
| Frame skipping | If a frame takes > 33 ms, reuse the previous mask for one frame | Keeps the bubble at 30 fps |
| Mask interval | Every second frame; every frame with high quality | Half the work; high quality follows movement more closely |
| Fine edges | Only with high quality: `CIGuidedFilter` enlarges the mask along the edges in the camera picture | Keeps strands of hair at little cost; `.accurate` takes longer than a frame and flickers more |

Vision runs on the Apple Neural Engine on Apple silicon, so it adds little CPU load. On Intel Macs it uses the GPU; there `.fast` is used by default.

### 7.3 Bubble window

- Borderless `NSPanel`, transparent, non-activating, above the overlay.
- Movable by dragging anywhere on it; snaps to corners with 24 pt margin.
- When the background is removed, it stays exactly where it is dropped, also partly off the screen (at least 60 pt stay on it), so the teacher can stand at the border or in a corner.
- Resizable from its edge; min 120 pt, max two thirds of the screen height.
- When background is removed, the window is fully transparent outside the person, so the teacher can "stand" next to the content.
- Included in the recording (it's a normal window), unless hidden.

### 7.4 Camera sources

- `AVCaptureDevice.DiscoverySession` for built-in, external (USB), and Continuity Camera (iPhone).
- An iPhone on a USB cable without Continuity Camera: its screen is a `.muxed` capture device once `kCMIOHardwarePropertyAllowScreenCaptureDevices` is set. The teacher opens the phone's Camera app; Chalkcast turns the picture as chosen, cuts it to 16:9 around the middle and takes 30 of its 60 pictures per second.
- macOS system video effects (Portrait, Studio Light, Center Stage) apply on top automatically when the user turns them on in Control Center; the app's own blur should be turned off if system Portrait is on, to avoid double blur.

---

## 8. Keyboard shortcuts

All global shortcuts are user-configurable. Defaults chosen to avoid common system and app shortcuts.

| Action | Default | Scope |
|---|---|---|
| Toggle draw / pointer mode | ⌥⌘D | Global |
| Start / stop recording | ⌥⌘R | Global |
| Pause / resume recording | ⌥⌘P | Global |
| Show / hide camera bubble | ⌥⌘C | Global |
| Show / hide whiteboard | ⌥⌘W | Global |
| Clear drawings | ⌥⌘K | Global |
| Pen / highlighter / shapes / text / laser / eraser | P, H, S, T, L, E | Draw mode |
| Color 1–6 | 1–6 | Draw mode |
| Width | [ and ] | Draw mode |
| Undo / redo | ⌘Z / ⇧⌘Z | Draw mode |
| Next / previous whiteboard page | → / ← | Whiteboard |
| Exit draw mode | Esc | Draw mode |

Global hotkeys are registered with the Carbon `RegisterEventHotKey` API (through the `KeyboardShortcuts` Swift package). This needs **no** Accessibility permission.

---

## 9. Permissions and privacy

### 9.1 Permissions

| Permission | Needed for | How |
|---|---|---|
| Screen & System Audio Recording | Screen capture, system audio | `CGPreflightScreenCaptureAccess()` / `CGRequestScreenCaptureAccess()`; user enables in System Settings and may need to restart the app |
| Camera | Webcam bubble | `NSCameraUsageDescription`; `AVCaptureDevice.requestAccess(for: .video)` |
| Microphone | Voice | `NSMicrophoneUsageDescription`; `AVCaptureDevice.requestAccess(for: .audio)` |

- Onboarding asks for each permission only when first needed, with a short explanation and a preview of why.
- macOS 15 periodically asks users to re-confirm screen recording access for apps. The app detects lost permission before every recording and shows a clear fix-it screen instead of failing silently.
- Accessibility permission is **not** required.

### 9.2 Privacy

- No account, no network calls except the update check.
- No analytics in v1. If added later: opt-in, off by default, with a visible toggle in Settings, and never including file names, window titles or recording content.
- Recordings, transcripts and settings stay on the Mac.
- Privacy manifest (`PrivacyInfo.xcprivacy`) declares the APIs used.

---

## 10. Settings and storage

| Data | Storage |
|---|---|
| Preferences (shortcuts, palette, quality, devices, bubble position) | `UserDefaults` via a typed `SettingsStore` with `@AppStorage`-style wrappers |
| Library metadata (title, date, duration, file path, thumbnail path, transcript path) | SwiftData store in Application Support |
| Recordings | Library folder (default `~/Movies/Chalkcast/`); app works if the user moves or deletes files in Finder (library rescans) |
| Thumbnails | `~/Library/Caches/<bundle id>/thumbnails/` |
| Whiteboard pages (P1: save/restore) | JSON (`Canvas` is `Codable`) in Application Support |

Settings changes apply **live**. No window reloads; drawings are never lost when settings change.

---

## 11. Performance targets

Measured on the baseline machine: **MacBook Air M1, 8 GB RAM**, 1080p30 recording, camera bubble with background removal, drawing active.

| Metric | Target |
|---|---|
| Pen latency (input to pixel) | ≤ 1 frame at 60 Hz (≈ 16 ms) after the OS event |
| Overlay idle CPU | ~0% (no display link when nothing animates) |
| Total app CPU while recording + camera + background removal | < 30% of one core on average |
| Memory while recording | < 300 MB |
| Dropped video frames in a 60-minute recording | < 0.1% |
| Camera bubble frame rate | 30 fps steady |
| Time from "stop" to file in library (60 min recording) | < 5 s (remux only) |
| App launch to ready | < 1 s |
| App download size | < 20 MB |
| Battery: 60 min recording on battery | Fan stays off on fanless/fan models at normal room temperature |

These are targets to validate in the performance milestone, not measured numbers.

Instruments templates used: Time Profiler, Metal System Trace, Allocations, Energy Log.

---

## 12. Distribution

| Item | Plan |
|---|---|
| Primary channel | Direct download (DMG), signed with Developer ID and notarized |
| Updates | Sparkle 2 with EdDSA-signed appcast hosted on GitHub Releases or the product site |
| Mac App Store | P2. ScreenCaptureKit and camera work in the sandbox; the library folder needs a security-scoped bookmark |
| Minimum OS | macOS 15.0 |
| Architectures | Universal (arm64 + x86_64) |
| Bundle ID | `<your reverse domain>.chalkcast` (must not reuse DrawPen's ID) |
| Hardened runtime entitlements | `com.apple.security.device.camera`, `com.apple.security.device.audio-input` |

---

## 13. Project setup and engineering practices

- **Repository**: new repo (not the DrawPen fork). DrawPen's MIT license notice kept in `THIRD_PARTY_NOTICES.md` if any algorithm is ported closely.
- **Xcode project** + local Swift packages for each module (section 3.3).
- **Swift 6** language mode, strict concurrency, warnings as errors in CI.
- **Lint/format**: SwiftLint + swift-format, run in CI.
- **Dependencies** (kept minimal):
  - `Sparkle`: auto-update.
  - `KeyboardShortcuts` (sindresorhus): global hotkeys and the shortcut recorder UI.
  - Everything else: Apple frameworks only.
- **CI**: GitHub Actions on macOS runners: build, unit tests, SwiftLint; on tag: archive, sign, notarize, DMG, Sparkle appcast.
- **Logging**: `os.Logger` with subsystems per module; a "Copy diagnostics" button in Settings exports recent logs (no recording content).
- **Crash reports**: Apple's built-in crash reporting; no third-party SDK in v1.

---

## 14. Testing strategy

| Level | What | How |
|---|---|---|
| Unit | Figure model, undo/redo, hit-testing, smoothing, timestamp offset math for pause/resume, bitrate/preset logic, file naming | XCTest / Swift Testing, run in CI |
| Snapshot | Figure rendering (Core Graphics renderer output compared to reference PNGs) | Swift Testing + image diff |
| Integration | Record 10 s of a test pattern window; check the file has video + audio tracks, correct duration, correct resolution | Runs on CI macOS runner where screen recording permission is available, otherwise manual |
| Manual test matrix | See below | Checklist per release |
| Performance | 60-minute recording on the baseline machine; record CPU, memory, dropped frames, temperature | Before every minor release |

Manual matrix (each release):

- 1 display / 2 displays / unplug display during recording
- Full-screen app (Keynote, PowerPoint, browser) + drawing + recording
- Switching Spaces while recording
- Wacom/XP-Pen tablet pressure; Sidecar with Apple Pencil
- Built-in camera, USB camera, Continuity Camera
- AirPods mic, USB mic, built-in mic; mic unplugged mid-recording
- Permission revoked between launches
- Force-quit during recording → recovery on next launch
- Low disk space

---

## 15. Milestones

Estimates assume one developer working with AI coding help; testing on real hardware is the main time cost.

| Milestone | Scope | Exit criteria |
|---|---|---|
| **M0 – Skeleton** (1 week) | Xcode project, modules, CI, menu bar app, settings store, permissions onboarding | Signed build launches, asks for permissions correctly |
| **M1 – Annotation** (2–3 weeks) | Overlay windows on all displays, pen, highlighter, shapes, text, laser, eraser, undo/redo, pointer mode, control bar, hotkeys | Draw over Keynote in full screen on 2 displays at 60 fps |
| **M2 – Recording** (2–3 weeks) | Display/window capture, mic + system audio, countdown, pause/resume, crash-safe writing, MP4 output, review window with trim | 60-min recording on M1 Air with no dropped frames; force-quit recovery works |
| **M3 – Camera** (2 weeks) | Bubble window, camera picker, blur, background removal, replacement, shapes, sizes | Bubble at steady 30 fps with removal while recording 1080p |
| **M4 – Polish & beta** (2 weeks) | Whiteboard pages, region capture, library window, onboarding polish, Sparkle updates, notarized DMG | Beta with 5–10 teachers |
| **M5 – v1.0** | Fixes from beta, performance pass, website, docs | Meets section 11 targets |
| **Later** | Transcripts, captions, chapters, separate camera track, editor, share links, Windows version | — |

---

## 16. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Screen recording permission confuses users (needs System Settings + sometimes restart) | Users think the app is broken | Clear onboarding with screenshots; detect state before every recording |
| macOS periodic permission re-confirmation | Recording fails unexpectedly | Pre-flight check before every recording |
| Background removal quality at hair/edges, poor lighting | Looks unprofessional | Temporal smoothing, edge feathering, "improve lighting" tip; blur as a safer default than full removal |
| Intel Macs too slow for live segmentation | Bubble stutters | Use `.fast` quality, 15 fps mask updates, or disable removal on Intel with a note |
| Overlay doesn't stay above some full-screen apps or new macOS versions | Drawings disappear | Test each macOS beta; window level and collection behavior kept in one place |
| Very long recordings → huge files | Disk fills | Size estimate shown before recording; disk monitoring; HEVC default |
| Scope creep toward Loom (hosting, links) | v1 never ships | Hosting explicitly out of v1; share via system share sheet |
| Name or trademark conflict | Forced rename | Check App Store, domains and trademarks before public beta |

---

## 17. Open questions

1. **Platform**: is Mac-only acceptable for v1? (This spec assumes yes.) A Windows version would be a separate native app later.
2. **Name**: "Chalkcast" is a working name; availability not yet checked.
3. **Business model**: free, one-time purchase, or subscription? Affects Mac App Store vs direct sale and whether a license system is needed.
4. **Minimum macOS**: 15 keeps the code simpler (mic capture inside ScreenCaptureKit). Supporting macOS 14 would add a separate AVCaptureSession mic path. How many target teachers are still on macOS 14?
5. **Hosting**: if share links are wanted later, which backend (own server, S3/R2, or upload to YouTube/Google Drive)?
6. **Languages**: which UI languages and transcript languages matter first?

---

## Appendix A. Apple frameworks used

| Framework | Used for |
|---|---|
| AppKit | Overlay, bubble and control windows; input events |
| SwiftUI | Settings, library, review, menu bar, control bar content |
| ScreenCaptureKit | Screen, window and region capture; system audio; microphone; screenshots |
| AVFoundation | Camera capture, asset writing, remux, trim/export, playback |
| VideoToolbox | Hardware HEVC/H.264 encoding (through AVAssetWriter) |
| Vision | Person segmentation |
| Core Image | Background blur, removal and replacement compositing |
| Metal / QuartzCore | Drawing overlay and bubble rendering |
| Core Text | Text figures |
| Speech | On-device transcription (P2) |
| SwiftData | Library metadata |
| ServiceManagement | Launch at login (`SMAppService.mainApp`) |
| os | Logging |

## Appendix B. What carries over from DrawPen

| DrawPen feature | Chalkcast |
|---|---|
| Tools: brush, pen, fade pen, shapes, text, highlighter, laser, eraser | Same tool set, reimplemented natively |
| Shift for straight lines | Kept |
| Whiteboard with dots/grid styles | Kept, plus chalkboard style and pages |
| Pointer mode, always-on drawings | Kept as pointer mode |
| Screenshot and zoom (beta) | Screenshot P1, zoom/spotlight P2 |
| Settings that reload the window and lose drawings | Fixed: all settings apply live |
| Undo only for add/remove | Fixed: every action is undoable |
| Analytics on by default with no toggle | Fixed: no analytics in v1; opt-in only if ever added |
