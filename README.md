<p align="center">
  <img src="docs/images/chalkcast-icon.png" width="128" height="128" alt="Chalkcast, a free screen recorder and screen annotation app for Mac">
</p>

<h1 align="center">Chalkcast: draw on your screen and record lessons on Mac</h1>

<p align="center">
  <strong>Free, open-source screen recorder for teachers, with screen annotation, a whiteboard and a webcam that removes your background.</strong><br>
  Draw over any app, talk, and appear in a camera bubble with the background removed in real time. Save an MP4 and share it anywhere.<br>
  Native macOS app. Works offline. No account, no watermark, no cloud.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%26%20Intel-universal-blue" alt="Universal app for Apple silicon and Intel">
  <img src="https://img.shields.io/badge/price-free-brightgreen" alt="Free">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="License: GPL 3.0"></a>
</p>

<p align="center">
  <a href="#features">Features</a> ·
  <a href="#who-it-is-for">Who it is for</a> ·
  <a href="#how-to-record-a-lesson-on-mac">How to record a lesson</a> ·
  <a href="#keyboard-shortcuts">Shortcuts</a> ·
  <a href="#install">Install</a> ·
  <a href="#faq">FAQ</a>
</p>

<!--
  Screenshots and a demo help people decide in seconds, and search engines show them in results.
  When they exist, put them in docs/images and replace this comment with, for example:

  <p align="center">
    <img src="docs/images/screen-annotation.png" width="800" alt="Drawing arrows and notes over slides on a Mac with Chalkcast">
  </p>

  Suggested pictures: drawing over slides; the chalkboard with maths; the webcam bubble with the background removed;
  the recording control bar; the library. A 20 to 40 second demo as a GIF or MP4 goes at the top.
-->

---

Chalkcast is a **Mac screen recorder made for teaching**. Teachers, tutors, lecturers, course creators and trainers use it to record lessons, homework explanations and software walkthroughs. It puts three tools that usually need separate apps into one menu bar app:

1. **Screen annotation**: draw on your screen over any app with a pen, highlighter, arrows, shapes, text and a laser pointer, or open a whiteboard or chalkboard.
2. **Screen recording**: record the full screen, one window or a region, with microphone and system audio, and save an MP4 file.
3. **Presenter webcam**: a floating camera bubble with **background removal, background blur or a virtual background**, so only you appear over your slides. No green screen needed.

Upload the MP4 to YouTube, Google Classroom, Moodle, Canvas, Teams or Google Drive, or paste it straight into a chat. Chalkcast does what people use Loom, ScreenFlow, OBS or a separate screen annotation app for, while everything stays on your Mac.

## Features

### Draw on screen (screen annotation for macOS)
- Smooth pen with pressure support for drawing tablets, highlighter, line, arrow, rectangle, ellipse and diamond
- Text, laser pointer with a fading glow, and a fade pen whose strokes disappear by themselves
- Select, move and resize, eraser, undo and redo (500 steps)
- Pointer mode: your drawings stay visible while you click the apps underneath
- Draw over slides, PDFs, browsers and any other app, on every connected display

### Whiteboard and chalkboard for Mac
- White board, black board or green chalkboard, with grid or lines
- Several pages, for a whole lesson or a step-by-step maths solution

### Screen recording with audio
- Record a full display, a single window (it follows the window) or a region
- Microphone with a live level meter, plus optional system audio
- 3-2-1 countdown, pause and resume into one file, time limit, cursor and click highlights
- 720p, 1080p or native resolution, H.264 or HEVC, MP4 output
- Crash-safe: a crash or power loss still leaves a playable recording
- Each new recording is **copied to the clipboard**, ready to paste in Slack, WhatsApp, Mail, Messages or Finder

### Webcam with background removal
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
- Private by design: no account, no analytics, no uploads

## Who it is for

| You are | Chalkcast helps you |
|---|---|
| **School teacher** | Record homework explanations, flipped-classroom videos and short clips for parents |
| **Tutor** | Solve maths and science problems on the chalkboard while students see your face |
| **University lecturer** | Record long lectures over slides, with handwriting for equations and diagrams |
| **Online course creator** | Make course videos with a clean webcam overlay and no watermark |
| **Corporate trainer** | Record software walkthroughs with arrows, highlights and click rings |

## How to record a lesson on Mac

1. Open Chalkcast from the menu bar. The first time, it asks step by step for Screen Recording, Camera and Microphone access.
2. Press ⌥⌘C to show the camera bubble, and choose background removal, blur or a virtual background.
3. Press ⌥⌘R, pick the screen, a window or a region, and wait for the 3-2-1 countdown.
4. Press ⌥⌘D to draw over your slides, or ⌥⌘W for the whiteboard. Press ⌥⌘D again to go back to clicking your apps.
5. Press ⌥⌘R to stop. The review window opens, and the MP4 is already on your clipboard.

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

There is no notarized download yet. Until there is, one command builds Chalkcast on your Mac and puts it in Applications. It needs [Xcode](https://apps.apple.com/app/xcode/id497799835) 16 or later, and installs [XcodeGen](https://github.com/yonaskolb/XcodeGen) with Homebrew if it is missing:

```bash
curl -fsSL https://raw.githubusercontent.com/raykibul/chalkcast/main/scripts/install.sh | bash
```

Run it again to update. The app is signed for your Mac only, so macOS asks again for Screen Recording, Camera and Microphone after each update. A Homebrew cask (`brew install --cask`) comes with the first notarized release.

### Build from source

You need Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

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

**What is a good free screen recorder for teachers on Mac?**
Chalkcast is made for that: it records your screen, your voice and your webcam, and lets you draw on the screen while you teach. It is free, has no watermark, and works offline.

**How do I draw on my screen while recording on macOS?**
Press ⌥⌘D to start drawing over any app, choose a tool in the control bar, and press ⌥⌘D again to go back to using your apps. Drawings are part of the recording.

**How do I record my screen and webcam at the same time on a Mac?**
Turn on the camera bubble, pick what to record (screen, window or region) and press ⌥⌘R. The bubble is recorded together with the screen.

**Can I remove my webcam background without a green screen?**
Yes. Chalkcast cuts you out of the background in real time with Apple's Vision framework. No green screen and no internet connection are needed.

**Is there a whiteboard app for Mac that records?**
Yes. Press ⌥⌘W for a whiteboard, blackboard or green chalkboard with several pages, and record it like any other screen.

**Can I use a drawing tablet?**
Yes. The pen follows the pressure of a drawing tablet. With a mouse or trackpad the line keeps an even width.

**Can I use my iPhone as a webcam without signing in to an Apple Account?**
Yes. Connect the iPhone with a USB cable, open its Camera app, and pick it in Chalkcast's camera menu.

**Is Chalkcast a free Loom alternative?**
For recording, yes: it is free and open source and saves MP4 files on your Mac. It has no cloud hosting or share links; you share the file yourself.

**Is there a watermark?**
No. Recordings are yours, with no watermark. Their length is limited only by the free space on your Mac, unless you set a time limit yourself.

**Does it upload my recordings anywhere?**
No. Everything, including background removal, runs on your Mac. There is no account and no analytics.

**Does Chalkcast work on Windows, iPad or Linux?**
Not yet. Chalkcast is a native Mac app for macOS 15 or later.

## How it is built

Chalkcast is split into Swift packages: `AnnotationKit` and `AnnotationRender` (drawing), `CaptureKit` (ScreenCaptureKit recording), `CameraKit` (camera, Vision segmentation, Core Image effects), `LibraryKit` (recordings library), `StudioKit` (editing), `PlatformKit` (settings, permissions, shortcuts) and `AppShell` (windows and menus).

- Full specification: [docs/chalkcast-tech-spec.md](docs/chalkcast-tech-spec.md)
- Module APIs: [docs/module-contracts.md](docs/module-contracts.md)
- Third-party code: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)

## License

Chalkcast is free software under the [GNU General Public License, version 3](LICENSE). You may use, study, share and change it. If you share a changed version, it has to be under the same license, with its source. Third-party code keeps its own licenses, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Acknowledgements

Inspired by [DrawPen](https://github.com/DmytroVasin/DrawPen). Chalkcast is a native rewrite and reuses none of its code.
