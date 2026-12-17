import CoreGraphics
import Foundation

/// What a running session reports.
public enum RecordingEvent: Sendable, Equatable {
    /// Microphone level, about 15 times a second, from `prepare()` on and also while paused.
    case level(AudioLevel)
    /// Recorded time in seconds, pauses not counted, about four times a second.
    case duration(TimeInterval)
    case warning(RecordingWarning)
    /// Where the recorded window is, from `prepare()` on and whenever that changes. Only for `CaptureTarget.window`.
    case window(WindowPlace)
    /// Nothing more is recorded, and the file is being finalized, which takes longer for longer recordings. nil after
    /// `stop()`. With an error, recording ended by itself.
    case finishing(RecordingError?)
    /// The session is over and the file is final. nil after `stop()`. With an error, recording ended by itself; call
    /// `stop()` to get the file that was saved. Always the last event. Not sent after `cancel()`.
    case stopped(RecordingError?)
}

/// Microphone level, linear from 0 to 1.
public struct AudioLevel: Sendable, Equatable {
    public var rms: Float
    public var peak: Float

    public init(rms: Float, peak: Float) {
        self.rms = rms
        self.peak = peak
    }

    /// `rms` in decibels relative to full scale, at least -120.
    public var rmsDecibels: Float { max(-120, 20 * log10(max(rms, .leastNormalMagnitude))) }
    /// `peak` in decibels relative to full scale, at least -120.
    public var peakDecibels: Float { max(-120, 20 * log10(max(peak, .leastNormalMagnitude))) }
}

/// Problems that do not end the recording.
public enum RecordingWarning: Sendable, Equatable {
    /// The chosen microphone went away. Recording continues, with the default microphone if `switchedToDefault`.
    case microphoneLost(switchedToDefault: Bool)
    /// Nothing but silence from the microphone for 10 seconds: muted or not connected.
    case microphoneSilent
    /// The microphone is heard again after `microphoneSilent`.
    case microphoneSignalReturned
    /// The picture can't be turned to where the recorded window is now, so the video may stand still.
    case windowNotFollowed
    /// The picture follows the window again after `windowNotFollowed`.
    case windowFollowed
}

public enum RecordingError: Error, Sendable, Equatable {
    case screenRecordingNotPermitted
    case microphoneNotPermitted
    /// The display or window to record does not exist (any more), or the region is outside the display.
    case targetUnavailable
    case noMicrophone
    /// The camera of a camera-only recording can't be opened or stopped working.
    case cameraUnavailable
    /// The output folder cannot be created or written to.
    case folderNotWritable
    /// The call does not fit the session's state, such as `beginWriting()` before `prepare()`.
    case invalidState
    /// Stopped before the first frame was recorded. There is no file.
    case nothingRecorded
    /// The session was cancelled. There is no file.
    case cancelled
    /// macOS ended the capture, for example because the display was unplugged.
    case captureStopped(String)
    /// The teacher ended the capture from the macOS menu bar.
    case captureStoppedByUser
    /// The file could not be written. What was written before stays in `.inprogress` for `RecordingRecovery`.
    case writingFailed(String)
    /// An interrupted recording has nothing playable in it.
    case notRecoverable
    case screenshotFailed
}

extension RecordingError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .screenRecordingNotPermitted: "Chalkcast is not allowed to record the screen."
        case .microphoneNotPermitted: "Chalkcast is not allowed to use the microphone."
        case .targetUnavailable: "The screen or window to record is not available."
        case .noMicrophone: "No microphone is connected."
        case .cameraUnavailable: "The camera can't be used. Another app may be using it."
        case .folderNotWritable: "Chalkcast can't write to the recordings folder."
        case .invalidState: "The recording is not in a state that allows this."
        case .nothingRecorded: "The recording was stopped before anything was recorded."
        case .cancelled: "The recording was cancelled."
        case .captureStopped(let reason): "Screen capture stopped: \(reason)"
        case .captureStoppedByUser: "Screen capture was stopped from the menu bar."
        case .writingFailed(let reason): "The recording could not be written: \(reason)"
        case .notRecoverable: "This recording could not be recovered."
        case .screenshotFailed: "The screenshot could not be taken."
        }
    }
}

public struct RecordingStatistics: Sendable, Equatable {
    /// Frames written from the source.
    public var framesWritten = 0
    /// Frames lost because the encoder could not keep up.
    public var framesDropped = 0
    /// Copies of the last frame written while the screen did not change.
    public var framesRepeated = 0
    public init() {}
}

public struct FinishedRecording: Sendable, Equatable {
    /// In the library folder. An `.mp4`, or the original `.mov` if converting it failed.
    public var url: URL
    /// Seconds.
    public var duration: TimeInterval
    public var videoSize: CGSize
    public var statistics: RecordingStatistics
}
