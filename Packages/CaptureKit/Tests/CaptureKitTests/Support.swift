import AVFoundation
import Foundation
import Testing

@testable import CaptureKit

/// A library folder that goes away with the test.
final class TemporaryLibrary: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "CaptureKitTests-\(UUID().uuidString)")

    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }

    /// Names of visible files.
    var files: [String] { names(in: url) }
    var inProgress: [String] { names(in: RecordingFiles.inProgressFolder(in: url)) }

    private func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    func configuration(
        preset: QualityPreset = .small,
        codec: VideoCodec = .hevc,
        microphone: Bool = true,
        systemAudio: Bool = false
    ) -> RecordingConfiguration {
        RecordingConfiguration(
            target: .display(1),
            preset: preset,
            codec: codec,
            capturesMicrophone: microphone,
            capturesSystemAudio: systemAudio,
            outputFolder: url
        )
    }
}

/// Runs a session on a manual source, letting the session keep up.
struct Rig {
    let source: SyntheticCaptureSource
    let session: RecordingSession

    init(
        _ configuration: RecordingConfiguration,
        script: SyntheticCaptureSource.Script = .init(),
        remux: @escaping Remuxer = passthroughRemux
    ) {
        source = SyntheticCaptureSource(pace: .manual, script: script)
        session = RecordingSession(configuration: configuration, source: source, remux: remux)
    }

    func advance(_ seconds: Double) async {
        var remaining = Int((seconds * 1000).rounded())
        while remaining > 0 {
            source.advance(by: Double(min(remaining, 100)) / 1000)
            remaining -= 100
            _ = await session.statistics  // runs after the samples just sent
        }
    }

    func sendFrame(luma: UInt8, at time: CMTime? = nil) async {
        source.sendFrame(at: time ?? source.now(), luma: luma)
        _ = await session.statistics
    }

    func begin(preroll: Double = 0.5) async throws {
        try await session.prepare()
        await advance(preroll)
        try await session.beginWriting()
    }

    /// Everything reported, once the session is over.
    func collectEvents() -> Task<[RecordingEvent], Never> {
        Task { [events = session.events] in
            var all: [RecordingEvent] = []
            for await event in events { all.append(event) }
            return all
        }
    }
}

extension [RecordingEvent] {
    var warnings: [RecordingWarning] { compactMap { if case .warning(let warning) = $0 { warning } else { nil } } }
}

/// What is really in a file, read back with AVFoundation.
struct Movie {
    struct Frame {
        let time: Double
        /// Brightness near the bottom of the picture, where nothing moves.
        let luma: Int
    }

    let duration: Double
    let size: CGSize
    let codec: CMFormatDescription.MediaSubType
    let videoEnd: Double
    let audioEnds: [Double]
    let audioChannels: [Int]
    let frames: [Frame]
    /// One array of 48 kHz mono samples per audio track, starting at time zero.
    let sound: [[Float]]

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url)
        duration = try await asset.load(.duration).seconds
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        size = try await video.load(.naturalSize)
        codec = try #require(try await video.load(.formatDescriptions).first).mediaSubType
        videoEnd = try await video.load(.timeRange).end.seconds
        var ends: [Double] = []
        var channels: [Int] = []
        var sound: [[Float]] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            ends.append(try await track.load(.timeRange).end.seconds)
            let format = try #require(try await track.load(.formatDescriptions).first)
            channels.append(Int(format.audioStreamBasicDescription?.mChannelsPerFrame ?? 0))
            sound.append(try Self.samples(of: track, in: asset))
        }
        audioEnds = ends
        audioChannels = channels
        self.sound = sound

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: video,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ]
        )
        reader.add(output)
        #expect(reader.startReading())
        var frames: [Frame] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let pixels = sample.imageBuffer else { continue }
            frames.append(Frame(time: sample.presentationTimeStamp.seconds, luma: Self.luma(pixels)))
        }
        #expect(reader.status == .completed)
        self.frames = frames
    }

    /// Brightness of the picture shown at `time`.
    func luma(at time: Double) -> Int? { frames.last { $0.time <= time }?.luma }

    var flashes: [Double] {
        zip(frames, frames.dropFirst()).filter { $0.luma < 150 && $1.luma >= 150 }.map { $1.time }
    }

    func beeps(track: Int) -> [Double] {
        var result: [Double] = []
        var lastLoud = -48_000
        for (index, sample) in sound[track].enumerated() where abs(sample) > 0.2 {
            if index - lastLoud > 4800 { result.append(Double(index) / 48_000) }
            lastLoud = index
        }
        return result
    }

    private static func samples(of track: AVAssetTrack, in asset: AVAsset) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000,
            ]
        )
        reader.add(output)
        #expect(reader.startReading())
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer() {
            guard let data = buffer.dataBuffer else { continue }
            // Place by timestamp, so that a hole in the track would show up as one.
            let start = Int((buffer.presentationTimeStamp.seconds * 48_000).rounded())
            if start > samples.count { samples += [Float](repeating: 0, count: start - samples.count) }
            try data.dataBytes().withUnsafeBytes { samples += $0.bindMemory(to: Float.self) }
        }
        #expect(reader.status == .completed)
        return samples
    }

    private static func luma(_ pixels: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return 0 }
        let row = CVPixelBufferGetHeight(pixels) * 3 / 4 * CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        return Int(base.load(fromByteOffset: row + CVPixelBufferGetWidth(pixels) / 2, as: UInt8.self))
    }
}

/// ffprobe's view of a file, as a second opinion.
enum FFprobe {
    static let path = "/opt/homebrew/bin/ffprobe"
    static var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: path) }

    struct Report: Decodable {
        struct Stream: Decodable {
            let codecName: String
            let codecTagString: String
            let width: Int?
            let height: Int?
            let duration: String?
        }
        struct Packet: Decodable {
            let streamIndex: Int
            let ptsTime: String?
        }
        struct Format: Decodable { let duration: String }
        let streams: [Stream]
        let packets: [Packet]
        let format: Format
    }

    static func report(_ url: URL) throws -> Report {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = [
            "-v", "error", "-show_streams", "-show_format", "-show_packets", "-of", "json", url.path,
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Report.self, from: data)
    }
}
