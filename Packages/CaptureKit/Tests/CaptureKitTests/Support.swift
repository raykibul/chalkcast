import AVFoundation
import Foundation
import Synchronization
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

    var locks: [String] {
        let folder = RecordingFiles.inProgressFolder(in: url)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
            $0.hasSuffix(".lock")
        }
    }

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
        seams: RecordingSession.Seams = .init()
    ) {
        source = SyntheticCaptureSource(pace: .manual, script: script)
        session = RecordingSession(configuration: configuration, source: source, seams: seams)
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

    static func report(_ url: URL) async throws -> Report {
        let child = try Child(
            URL(filePath: path),
            ["-v", "error", "-show_streams", "-show_format", "-show_packets", "-of", "json", url.path]
        )
        let data = try #require(await child.output(within: .seconds(60)))
        #expect(await child.exit(within: .seconds(10)) == 0)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Report.self, from: data)
    }
}

/// Another process, with a limit on every wait: `Process.waitUntilExit()` can hang although the process is gone.
final class Child: Sendable {
    private let firstChunk: Task<Data, Never>
    private let allOutput: Task<Data, Never>
    private let status: Task<Int32?, Never>
    let processIdentifier: pid_t

    init(_ executable: URL, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let (chunks, chunkSink) = AsyncStream<Data>.makeStream()
        let (firsts, firstSink) = AsyncStream<Data>.makeStream()
        let pipe = Pipe()
        process.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                chunkSink.finish()
                firstSink.finish()
            } else {
                chunkSink.yield(data)
                firstSink.yield(data)
                firstSink.finish()
            }
        }
        let (exits, exitSink) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { process in
            exitSink.yield(
                process.terminationReason == .uncaughtSignal ? -process.terminationStatus : process.terminationStatus
            )
            exitSink.finish()
        }
        firstChunk = Task { await firsts.first { _ in true } ?? Data() }
        allOutput = Task { await chunks.reduce(into: Data()) { $0 += $1 } }
        status = Task { await exits.first { _ in true } }
        try process.run()
        processIdentifier = process.processIdentifier
    }

    func firstOutput(within limit: Duration) async -> Data? { await value(firstChunk, limit) }
    func output(within limit: Duration) async -> Data? { await value(allOutput, limit) }
    /// The exit status, or minus the signal that ended the process. nil when it is still running after `limit`.
    func exit(within limit: Duration) async -> Int32? { await value(status, limit) ?? nil }

    /// Only does something while the process is known to run.
    func killIfRunning() async {
        if await exit(within: .milliseconds(50)) == nil { kill(processIdentifier, SIGKILL) }
    }

    private func value<T: Sendable>(_ task: Task<T, Never>, _ limit: Duration) async -> T? {
        await outcome(of: task, by: .now + limit)?.get()
    }
}

/// Something tests switch while a session runs.
final class Switch: Sendable {
    private let state: Mutex<Bool>
    init(_ isOn: Bool) { state = Mutex(isOn) }
    var isOn: Bool {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

/// Delivers everything late, like a capture pipeline does.
final class LateSource: CaptureSource {
    let source: SyntheticCaptureSource
    let delay: DispatchTimeInterval
    private let queue = DispatchQueue(label: "late")

    init(_ source: SyntheticCaptureSource, by delay: DispatchTimeInterval) {
        self.source = source
        self.delay = delay
    }

    func now() -> CMTime { source.now() }
    func start(
        _ configuration: RecordingConfiguration,
        handler: @escaping @Sendable (CaptureOutput) -> Void
    ) async throws -> CGSize {
        try await source.start(configuration) { [queue, delay] output in
            queue.asyncAfter(deadline: .now() + delay) { handler(output) }
        }
    }
    func stop() async { await source.stop() }
    func useDefaultMicrophone() async throws { try await source.useDefaultMicrophone() }
}
