import AVFoundation
import Synchronization
import Testing

@testable import LibraryKit

@Suite(.serialized) struct ExporterTests {
    private let folder: TemporaryFolder

    init() throws { folder = try TemporaryFolder() }

    @Test(arguments: ExportPreset.allCases)
    func mixesBothAudioTracksIntoOne(preset: ExportPreset) async throws {
        let movie = try await TestMovie(tones: TestMovie.micAndSystem).write(to: folder("a.mp4"))
        let output = folder("out.mp4")
        try await Exporter.export(movie, preset: preset, to: output)

        #expect(try await Inspect.tracks(.audio, in: output).count == 1)
        // Both at the level they were recorded at (0.25).
        #expect(abs(try await Inspect.amplitude(of: 440, in: output) - 0.25) < 0.05)
        #expect(abs(try await Inspect.amplitude(of: 1_000, in: output) - 0.25) < 0.05)
        #expect(try await Inspect.frames(in: output).map(\.number) == Array(0..<90))
        #expect(abs(try await Inspect.duration(of: output) - 3) < 0.05)
        #expect(try folder.contents == ["a.mp4", "out.mp4"])
    }

    @Test func originalKeepsTheVideoUntouched() async throws {
        let single = try await TestMovie(codec: .hevc).write(to: folder("a.mp4"))
        try await Exporter.export(single, preset: .original, to: folder("copy.mp4"))
        #expect(try Data(contentsOf: single) == Data(contentsOf: folder("copy.mp4")))

        let double = try await TestMovie(codec: .hevc, tones: TestMovie.micAndSystem).write(to: folder("b.mp4"))
        try await Exporter.export(double, preset: .original, to: folder("mixed.mp4"))
        #expect(try await Inspect.codec(of: folder("mixed.mp4")) == .hevc)
        #expect(try await Inspect.storedSampleCount(in: folder("mixed.mp4")) == 90)
    }

    @Test func originalOfAnEditedMovieDoesNotRevealItsHiddenStart() async throws {
        // Other editors cut between keyframes by telling players to skip the first pictures.
        let movie = try await TestMovie(reordersFrames: true, tones: TestMovie.micAndSystem).write(to: folder("a.mov"))
        let edited = folder("edited.mov")
        let range = CMTimeRange(start: CMTime(value: 900, timescale: 600), end: CMTime(value: 1_500, timescale: 600))
        try await PassthroughExport.run(AVURLAsset(url: movie), range: range, to: edited) { _ in }
        #expect(try await Inspect.frameNumber(in: edited, at: 0) == 45)

        for preset in ExportPreset.allCases {
            let output = folder("\(preset.rawValue).mp4")
            try await Exporter.export(edited, preset: preset, to: output)
            #expect(try await Inspect.frameNumber(in: output, at: 0) == 45)
            #expect(abs(try await Inspect.duration(of: output) - 1) < 0.05)
        }
    }

    @Test func movBecomesMP4() async throws {
        let movie = try await TestMovie().write(to: folder("a.mov"))
        try await Exporter.export(movie, preset: .original, to: folder("out.mp4"))
        let header = try Data(contentsOf: folder("out.mp4")).prefix(12).suffix(8)
        #expect(String(decoding: header.prefix(4), as: UTF8.self) == "ftyp")
        #expect(String(decoding: header.suffix(4), as: UTF8.self) != "qt  ")
        #expect(try await Inspect.frames(in: folder("out.mp4")).count == 90)
    }

    @Test(arguments: [
        (CGSize(width: 2560, height: 1600), CGSize(width: 1152, height: 720)),
        (CGSize(width: 1080, height: 1920), CGSize(width: 720, height: 1280)),
        (CGSize(width: 320, height: 180), CGSize(width: 320, height: 180)),
    ])
    func scalesDownOnly(size: CGSize, expected: CGSize) async throws {
        let movie = try await TestMovie(size: size, frameCount: 10, codec: .hevc, tones: []).write(to: folder("a.mp4"))
        try await Exporter.export(movie, preset: .hd720, to: folder("out.mp4"))
        #expect(try await MovieInfo.load(folder("out.mp4")).displaySize == expected)
        #expect(try await Inspect.codec(of: folder("out.mp4")) == .h264)
        #expect(try await Inspect.frameNumber(in: folder("out.mp4"), at: 0.1) == 3)
        #expect(try await Inspect.tracks(.audio, in: folder("out.mp4")).isEmpty)
    }

    @Test func rotatedMoviesStayUpright() async throws {
        let rotated = TestMovie(
            size: CGSize(width: 1920, height: 1080),
            frameCount: 5,
            transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        )
        let movie = try await rotated.write(to: folder("a.mp4"))
        try await Exporter.export(movie, preset: .hd720, to: folder("out.mp4"))
        #expect(try await MovieInfo.load(folder("out.mp4")).displaySize == CGSize(width: 720, height: 1280))
    }

    @Test func sizesAndBitRates() {
        #expect(
            ExportPreset.hd1080.fittedSize(CGSize(width: 3440, height: 1440)) == CGSize(width: 1920, height: 804)
        )
        #expect(
            ExportPreset.hd1080.fittedSize(CGSize(width: 1729, height: 1081)) == CGSize(width: 1728, height: 1080)
        )
        #expect(ExportPreset.hd720.bitRate(sourceBitRate: 8_000_000, sourceIsHEVC: true) == 1_500_000)
        #expect(ExportPreset.hd1080.bitRate(sourceBitRate: 1_000_000, sourceIsHEVC: true) == 1_750_000)
    }

    @Test func sparseMoviesKeepTheirLength() async throws {
        let sparse = TestMovie(frameCount: 3, frameTimes: [0, 1, 4], length: 8, tones: TestMovie.micAndSystem)
        let movie = try await sparse.write(to: folder("a.mp4"))
        for preset in ExportPreset.allCases {
            let output = folder("\(preset.rawValue).mp4")
            try await Exporter.export(movie, preset: preset, to: output)
            #expect(try await Inspect.frames(in: output).map(\.number) == [0, 1, 2])
            let video = try await Inspect.tracks(.video, in: output)[0].load(.timeRange)
            #expect(abs(video.duration.seconds - 8) < 0.05)
        }
    }

    /// Other apps write movies whose picture starts after the sound.
    @Test(arguments: [0.033, 0.2], [[TestMovie.Tone(frequency: 440)], TestMovie.micAndSystem])
    func acceptsAPictureThatStartsLate(delay: Double, tones: [TestMovie.Tone]) async throws {
        let late = TestMovie(
            frameCount: 60,
            frameTimes: (0..<60).map { delay + Double($0) / 30 },
            length: delay + 2,
            tones: tones
        )
        let movie = try await late.write(to: folder("a.mp4"))
        for preset in ExportPreset.allCases {
            let output = folder("\(preset.rawValue).mp4")
            try await Exporter.export(movie, preset: preset, to: output)
            // Reading fills the time before the first picture with an extra frame.
            let pictures = try await Inspect.frames(in: output).filter { $0.time > delay - 0.01 }
            #expect(pictures.map(\.number) == Array(0..<60))
            #expect(abs(try await Inspect.duration(of: output) - delay - 2) < 0.05)
        }
        for method in TrimMethod.allCases {
            let range = CMTimeRange(start: .zero, end: CMTime(value: 1, timescale: 1))
            let result = try await Trimmer.trim(movie, keeping: range, method: method, to: folder("\(method).mp4"))
            #expect(try await Inspect.frames(in: result.url).first?.number == 0)
            #expect(abs(result.duration - 1) < 0.05)
        }
    }

    @Test func reportsRisingProgress() async throws {
        let movie = try await TestMovie(tones: TestMovie.micAndSystem).write(to: folder("a.mp4"))
        for preset in ExportPreset.allCases {
            let values = Mutex<[Double]>([])
            try await Exporter.export(movie, preset: preset, to: folder("out.mp4")) { value in
                values.withLock { $0.append(value) }
            }
            let seen = values.withLock { $0 }
            #expect(seen.last == 1)
            #expect(seen.count > 2)
            #expect(seen == seen.sorted())
        }
    }

    @Test(arguments: ExportPreset.allCases)
    func cancellingLeavesNothingBehind(preset: ExportPreset) async throws {
        let long = TestMovie(size: CGSize(width: 1280, height: 720), frameCount: 900, tones: TestMovie.micAndSystem)
        let movie = try await long.write(to: folder("a.mp4"))
        let existing = Data("an earlier export".utf8)
        try existing.write(to: folder("out.mp4"))
        let output = folder("out.mp4")
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            try await Exporter.export(movie, preset: preset, to: output) { _ in signal.yield() }
        }
        for await _ in started { break }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try folder.contents == ["a.mp4", "out.mp4"])
        #expect(try Data(contentsOf: output) == existing)
    }

    @Test func copyInPiecesMatchesAndCanBeCancelled() async throws {
        let data = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })
        try data.write(to: folder("a"))
        try await FileCopy.copyInPieces(folder("a"), to: folder("b"), pieceSize: 4_096) { _ in }
        #expect(try Data(contentsOf: folder("b")) == data)

        let (source, target) = (folder("a"), folder("c"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await FileCopy.copyInPieces(source, to: target, pieceSize: 4_096) { _ in }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func refusesBadInput() async throws {
        let movie = try await TestMovie(frameCount: 10).write(to: folder("a.mp4"))
        try Data("not a movie".utf8).write(to: folder("b.mp4"))
        await #expect(throws: LibraryError.destinationIsSource) {
            try await Exporter.export(movie, preset: .hd720, to: movie)
        }
        await #expect(throws: LibraryError.notAMovie) {
            try await Exporter.export(folder("b.mp4"), preset: .hd720, to: folder("out.mp4"))
        }
        await #expect(throws: LibraryError.fileMissing) {
            try await Exporter.export(folder("c.mp4"), preset: .hd720, to: folder("out.mp4"))
        }
        #expect(try folder.contents == ["a.mp4", "b.mp4"])
    }
}
