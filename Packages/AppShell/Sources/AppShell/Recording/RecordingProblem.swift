import AVFoundation
import CaptureKit
import Foundation

/// Something the teacher should know about while the recording goes on (spec 6.4, 6.6, 6.7).
enum RecordingProblem: Equatable, Identifiable {
    case microphoneSilent
    case microphoneLost(switchedToDefault: Bool)
    case lowDiskSpace(freeBytes: Int64)
    case driveMissing
    case droppingFrames
    case windowHidden
    /// The picture can't be turned to where the window is now.
    case windowNotFollowed
    case cameraNotInVideo
    case microphoneNotChanged
    /// The capture could not be told about a window that viewers should see.
    case windowMissing
    /// Only for recordings of the camera.
    case cameraLost

    var id: String {
        switch self {
        case .microphoneSilent: "microphone silent"
        case .microphoneLost: "microphone lost"
        case .lowDiskSpace: "low disk"
        case .driveMissing: "drive missing"
        case .droppingFrames: "dropping frames"
        case .windowHidden: "window hidden"
        case .windowNotFollowed: "window not followed"
        case .cameraNotInVideo: "camera not in video"
        case .microphoneNotChanged: "microphone not changed"
        case .windowMissing: "window missing"
        case .cameraLost: "camera lost"
        }
    }

    var notice: RecordingNotice {
        func make(_ symbol: String, _ title: String, _ message: String) -> RecordingNotice {
            RecordingNotice(id: id, tone: .warning, symbol: symbol, title: title, message: message)
        }
        return switch self {
        case .microphoneSilent:
            make(
                "mic.slash.fill",
                "Your microphone is silent",
                "Nothing has been heard for 10 seconds. Check that it is switched on and not muted."
            )
        case .microphoneLost(true):
            make(
                "mic.badge.xmark",
                "Your microphone was disconnected",
                "The recording goes on with the Mac’s default microphone."
            )
        case .microphoneLost(false):
            make(
                "mic.slash.fill",
                "Your microphone was disconnected",
                "The recording goes on without your voice. No other microphone is connected."
            )
        case .lowDiskSpace(let free):
            make(
                "internaldrive",
                "The disk is almost full",
                "\(free.formatted(.byteCount(style: .file))) are left. The recording stops and is saved before the disk is full."
            )
        case .driveMissing:
            make(
                "externaldrive.badge.xmark",
                "The drive for your recordings is gone",
                "Connect it again, or stop now to save what is possible."
            )
        case .droppingFrames:
            make(
                "gauge.with.dots.needle.100percent",
                "The video may stutter",
                "This Mac can’t keep up. Close other apps, or choose a smaller quality for the next recording."
            )
        case .windowHidden:
            make(
                "macwindow.badge.plus",
                "The recorded window is out of sight",
                "It is closed, minimized or on another desktop. Viewers see its last picture and hear you until it is back."
            )
        case .windowNotFollowed:
            make(
                "macwindow.on.rectangle",
                "The video can’t follow the window",
                "Viewers may see a still or cut-off picture. Chalkcast keeps trying. If this stays, stop and record again."
            )
        case .cameraNotInVideo:
            make(
                "person.crop.circle.badge.exclamationmark",
                "Your camera is not in the video",
                "What you record is too small for the camera bubble. Make the window larger, or record a larger area."
            )
        case .microphoneNotChanged:
            make(
                "mic.badge.xmark",
                "The microphone could not be changed",
                "This recording goes on with the one it started with. The next one uses your new choice."
            )
        case .windowMissing:
            make(
                "eye.slash",
                "A window may be missing from the video",
                "Viewers may not see the camera, drawings or whiteboard you opened last. Chalkcast keeps trying to add it."
            )
        case .cameraLost:
            make(
                "video.slash.fill",
                "Your camera is off or disconnected",
                "The video shows its last picture, and your voice is still recorded. The picture returns with the camera."
            )
        }
    }
}

/// The microphone mode the teacher picked in macOS. Chalkcast can only show it.
enum MicrophoneMode: Equatable {
    case standard, voiceIsolation, wideSpectrum, automatic

    static var current: MicrophoneMode {
        switch MicrophoneDevices.activeMode {
        case .voiceIsolation: .voiceIsolation
        case .wideSpectrum: .wideSpectrum
        case .standard: .standard
        default: .automatic
        }
    }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .voiceIsolation: "Voice Isolation"
        case .wideSpectrum: "Wide Spectrum"
        case .automatic: "Automatic"
        }
    }
}
