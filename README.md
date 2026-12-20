<p align="center">
  <img src="docs/images/chalkcast-icon.png" width="128" height="128" alt="Chalkcast app icon">
</p>

<h1 align="center">Chalkcast: Mac screen recorder with drawing and webcam background removal</h1>

<p align="center">
  <strong>Free, open-source lesson recorder for macOS.</strong><br>
  Draw on your screen, talk, and appear in a webcam bubble with the background removed in real time.<br>
  Native Swift app. Works offline. No account, no watermark, no cloud.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-universal-blue" alt="Universal app for Apple silicon and Intel">
</p>

---

Chalkcast is a **screen recorder for Mac** made for teachers, tutors, course creators and trainers. It puts three tools in one menu bar app:

1. **Screen annotation**: draw over any app with a pen, highlighter, arrows, shapes, text and a laser pointer, or switch to a whiteboard or chalkboard.
2. **Screen recording**: record the full screen, one window or a region, with microphone and system audio, and save an MP4 file.
3. **Presenter webcam**: a floating camera bubble with **background blur, background removal or a virtual background**, so only you appear over your slides.

The result is an MP4 file you can upload to YouTube, Google Classroom, Moodle, Canvas or Google Drive, or paste straight into a chat. It works like Loom, ScreenFlow or OBS for recording lessons, but everything stays on your Mac.

## Features

### Draw on screen (screen annotation for macOS)
- Smooth pen with pressure support for drawing tablets, highlighter, line, arrow, rectangle, ellipse and diamond
- Text, laser pointer with a fading glow, and a fade pen whose strokes disappear by themselves
- Select, move and resize, eraser, undo and redo (500 steps)
- Whiteboard and blackboard ("chalkboard") with grid or lines and several pages
- Pointer mode: your drawings stay visible while you click the apps underneath
- Works on every connected display

### Screen recording
- Record a full display, a single window (it follows the window) or a region
- Microphone with a live level meter, plus optional system audio
- 3-2-1 countdown, pause and resume into one file, time limit, cursor and click highlights
- 720p, 1080p or native resolution, H.264 or HEVC, MP4 output
- Crash-safe: a crash or power loss still leaves a playable recording
- Each new recording is **copied to the clipboard**, ready to paste in Slack, Mail, Messages or Finder

### Webcam bubble with background removal
- Real-time **background removal** (only you, over the screen), **background blur** or a **virtual background**, done on the Mac with Apple's Vision framework
- Optional outline or glow around you, and a High Quality mode with finer edges around hair
- Circle or rounded rectangle, sizes S to XL or free resize, drag it anywhere, even partly off screen
- Mirror, camera picker, camera-only recording
- **Use your iPhone as a webcam over USB**, with no Apple Account needed

### Library and review
- A review window after every recording: play, rename, trim start and end without re-encoding
- Library with thumbnails, search and sort; Show in Finder, copy, share via AirDrop, Mail or Messages
- Export a smaller copy for messaging apps

### Studio: edit after recording
- Open a recording in the Studio from its review window or the library
- Timeline with a preview that plays the edit as it is
- Split at the playhead, cut, copy and paste clips, move them earlier or later, delete, undo and redo
- Add other videos and pictures at the playhead, with the Add button or by dragging files from Finder
- Choose how long a picture stays, and which part of a video plays
- Save the edit as a new recording in the library; the recordings you used stay as they are

### Made for the Mac
- Native Swift 6, AppKit, SwiftUI, Metal, ScreenCaptureKit and AVFoundation: fast, quiet and battery friendly
- Menu bar app with a floating control bar that is hidden from the recording
- Global keyboard shortcuts you can change, launch at login

## Keyboard shortcuts

| Action | Default shortcut |
|---|---|
| Start / stop drawing | ⌥⌘D |
| Start / stop recording | ⌥⌘R |
| Pause / resume recording | ⌥⌘P |
| Show / hide camera bubble | ⌥⌘C |
| Show / hide whiteboard | ⌥⌘W |
| Clear drawings | ⌥⌘K |

All of them can be changed in Settings.

## Requirements

- macOS 15 Sequoia or later
- Apple silicon or Intel Mac
- Permissions: Screen Recording, and Camera and Microphone if you use them. Chalkcast asks for each one step by step.

## Install

There is no signed download yet. To build Chalkcast from source you need Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
git clone https://github.com/raykibul/chalkcast.git
cd chalkcast
make run       # build and launch
```

Other commands:

```bash
make build     # generate the Xcode project and build the app
make test      # unit tests for every package
make lint      # swift-format
make dmg       # DMG for this Mac, signed for development
```

The Xcode project is generated from `project.yml` and is not committed. To sign with your own team, change `DEVELOPMENT_TEAM` there. [docs/releasing.md](docs/releasing.md) explains how to make a version that other people can install.

## FAQ

**How do I record my screen and webcam at the same time on a Mac?**
Turn on the camera bubble, pick what to record (screen, window or region) and press ⌥⌘R. The bubble is recorded together with the screen.

**Can I remove my webcam background without a green screen?**
Yes. Chalkcast cuts you out of the background in real time with Apple's Vision framework. No green screen and no internet connection are needed.

**How do I draw on my screen while recording on macOS?**
Press ⌥⌘D to start drawing over any app, choose a tool in the control bar, and press ⌥⌘D again to go back to using your apps. Drawings are part of the recording.

**Can I use my iPhone as a webcam without signing in to an Apple Account?**
Yes. Connect the iPhone with a USB cable, open its Camera app, and pick it in Chalkcast's camera menu.

**Is Chalkcast a free Loom alternative?**
For recording, yes: it is free and open source and saves MP4 files on your Mac. It has no cloud hosting or share links; you share the file yourself.

**Does it upload my recordings anywhere?**
No. Everything, including background removal, runs on your Mac.

## How it is built

Chalkcast is split into Swift packages: `AnnotationKit` and `AnnotationRender` (drawing), `CaptureKit` (ScreenCaptureKit recording), `CameraKit` (camera, Vision segmentation, Core Image effects), `LibraryKit` (recordings library), `StudioKit` (editing), `PlatformKit` (settings, permissions, shortcuts) and `AppShell` (windows and menus).

- Full specification: [docs/chalkcast-tech-spec.md](docs/chalkcast-tech-spec.md)
- Module APIs: [docs/module-contracts.md](docs/module-contracts.md)
- Third-party code: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## Acknowledgements

Inspired by [DrawPen](https://github.com/DmytroVasin/DrawPen). Chalkcast is a native rewrite and reuses none of its code.
