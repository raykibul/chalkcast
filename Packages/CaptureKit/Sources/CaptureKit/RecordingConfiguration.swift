import CoreGraphics
import Foundation

/// Size, frame rate and bitrate of a recording. Raw values are stored in settings.
public enum QualityPreset: String, CaseIterable, Sendable {
    /// 720p, 30 fps.
    case small
    /// 1080p, 30 fps. The default.
    case standard
    /// 1080p, 60 fps.
    case smooth
    /// The target's own pixel size, 30 fps.
    case native

    public var framesPerSecond: Int { self == .smooth ? 60 : 30 }

    /// Average video bitrate in bits per second.
    public func bitrate(for codec: VideoCodec) -> Int {
        switch (self, codec) {
        case (.small, .hevc): 2_000_000
        case (.small, .h264): 3_500_000
        case (.standard, .hevc): 4_000_000
        case (.standard, .h264): 7_000_000
        case (.smooth, .hevc): 6_000_000
        case (.smooth, .h264): 10_000_000
        case (.native, .hevc): 8_000_000
        case (.native, .h264): 14_000_000
        }
    }

    /// Size of the video for a target of `source` pixels: fits the preset's box, keeps the aspect ratio, never scales
    /// up, and is even in both directions as the encoders need. The box is turned for portrait targets.
    public func videoSize(for source: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return CGSize(width: 2, height: 2) }
        var scale: CGFloat = 1
        if let box = landscapeBox {
            let isPortrait = source.height > source.width
            let width = isPortrait ? box.height : box.width
            let height = isPortrait ? box.width : box.height
            scale = min(1, width / source.width, height / source.height)
        }
        func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded() * 2) }
        return CGSize(width: even(source.width), height: even(source.height))
    }

    private var landscapeBox: CGSize? {
        switch self {
        case .small: CGSize(width: 1280, height: 720)
        case .standard, .smooth: CGSize(width: 1920, height: 1080)
        case .native: nil
        }
    }
}

/// Video codec. Raw values are stored in settings.
public enum VideoCodec: String, CaseIterable, Sendable {
    /// Smaller files. The default.
    case hevc
    /// Larger files that play everywhere.
    case h264
}

/// What to record.
public enum CaptureTarget: Sendable, Equatable {
    case display(CGDirectDisplayID)
    /// Follows the window when it moves.
    case window(CGWindowID)
    /// Part of a display. The rectangle is in points relative to that display, origin at its top left.
    case region(CGDirectDisplayID, CGRect)
    /// The camera picture, full frame. CaptureKit has no camera: the app passes a `CaptureSource` of its own, and
    /// `ScreenCaptureSource` refuses this target.
    case camera
}

/// Everything a recording needs to know up front.
public struct RecordingConfiguration: Sendable {
    public var target: CaptureTarget
    public var preset: QualityPreset
    public var codec: VideoCodec
    /// Records a microphone track. Set this to false when the teacher has not granted microphone access.
    public var capturesMicrophone: Bool
    /// `MicrophoneDevice.id`, or nil for the system default.
    public var microphoneID: String?
    /// Records what the Mac plays, without Chalkcast's own sounds.
    public var capturesSystemAudio: Bool
    public var showsCursor: Bool
    /// The windows of this app that viewers should see, such as a drawing overlay. All its others, also those opened
    /// later, stay out of the video. Not used for `CaptureTarget.window`, which records that window only.
    public var visibleWindowIDs: [CGWindowID]
    /// The library folder. Files being written live in its hidden `.inprogress` folder.
    public var outputFolder: URL
    /// Used in the file name, "YYYY-MM-DD HH.mm – title".
    public var title: String

    public init(
        target: CaptureTarget,
        preset: QualityPreset = .standard,
        codec: VideoCodec = .hevc,
        capturesMicrophone: Bool = true,
        microphoneID: String? = nil,
        capturesSystemAudio: Bool = false,
        showsCursor: Bool = true,
        visibleWindowIDs: [CGWindowID] = [],
        outputFolder: URL,
        title: String = "Lesson"
    ) {
        self.target = target
        self.preset = preset
        self.codec = codec
        self.capturesMicrophone = capturesMicrophone
        self.microphoneID = microphoneID
        self.capturesSystemAudio = capturesSystemAudio
        self.showsCursor = showsCursor
        self.visibleWindowIDs = visibleWindowIDs
        self.outputFolder = outputFolder
        self.title = title
    }
}
