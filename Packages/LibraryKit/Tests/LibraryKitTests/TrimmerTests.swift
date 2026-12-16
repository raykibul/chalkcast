import AVFoundation
import Testing

@testable import LibraryKit

private func seconds(_ start: Double, _ end: Double) -> CMTimeRange {
    CMTimeRange(
        start: CMTime(seconds: start, preferredTimescale: 600),
        end: CMTime(seconds: end, preferredTimescale: 600)
    )
}

@Suite(.serialized) struct TrimmerTests {
    private let folder: TemporaryFolder

    init() throws { folder = try TemporaryFolder() }

    @Test func startBetweenKeyframesMovesBackToTheKeyframe() async throws {
        let movie = try await TestMovie(tones: TestMovie.micAndSystem).write(to: folder("a.mp4"))
        let result = try await Trimmer.trim(movie, keeping: seconds(1.5, 2.5), to: folder("b.mp4"))

        #expect(result.plan.requestedRange == seconds(1.5, 2.5))
        #expect(abs(result.plan.keptRange.start.seconds - 1) < 0.001)
        #expect(abs(result.plan.extraAtStart - 0.5) < 0.001)
        #expect(abs(result.duration - 1.5) < 0.05)
        #expect(try await Inspect.frames(in: result.url).map(\.number) == Array(30..<75))
        // Nothing the teacher cut off may remain in the file, not even hidden.
        #expect(try await Inspect.storedSampleCount(in: result.url) <= 47)
    }

    @Test func startOnAKeyframeIsExact() async throws {
        let movie = try await TestMovie().write(to: folder("a.mp4"))
        for start in [1.0, 0.995] {
            let plan = try await Trimmer.plan(for: movie, keeping: seconds(start, 3))
            #expect(plan.keptRange.start.seconds == 1)
            #expect(plan.extraAtStart == 0)
        }
    }

    @Test func singleKeyframeMovieCanOnlyLoseItsEnd() async throws {
        let movie = try await TestMovie(keyframeInterval: 1_000).write(to: folder("a.mov"))
        let result = try await Trimmer.trim(movie, keeping: seconds(2, 2.5), to: folder("b.mov"))
        #expect(result.plan.keptRange.start == .zero)
        #expect(try await Inspect.frames(in: result.url).map(\.number) == Array(0..<75))
    }

    @Test(arguments: [AVVideoCodecType.h264, .hevc])
    func worksWithReorderedFrames(codec: AVVideoCodecType) async throws {
        let movie = try await TestMovie(codec: codec, reordersFrames: true).write(to: folder("a.mp4"))
        let result = try await Trimmer.trim(movie, keeping: seconds(1.2, 2.2), to: folder("b.mp4"))
        let first = Int((result.plan.keptRange.start.seconds * 30).rounded())
        #expect((26...30).contains(first))
        #expect(try await Inspect.frames(in: result.url).map(\.number) == Array(first..<66))
    }

    @Test func reencodingStartsExactlyWhereAsked() async throws {
        let movie = try await TestMovie(codec: .hevc, tones: TestMovie.micAndSystem).write(to: folder("a.mp4"))
        let result = try await Trimmer.trim(
            movie,
            keeping: seconds(1.5, 2.5),
            method: .reencode,
            to: folder("b.mp4")
        )
        #expect(result.plan.keptRange == result.plan.requestedRange)
        #expect(try await Inspect.frames(in: result.url).map(\.number) == Array(45..<75))
        #expect(abs(result.duration - 1) < 0.05)
        #expect(try await Inspect.codec(of: result.url) == .hevc)
        #expect(try await Inspect.amplitude(of: 440, in: result.url, track: 0) > 0.2)
        #expect(try await Inspect.amplitude(of: 1_000, in: result.url, track: 1) > 0.2)
    }

    /// Screen recordings have no frames while nothing moves.
    @Test(arguments: TrimMethod.allCases)
    func keepsAStillPictureInSparseMovies(method: TrimMethod) async throws {
        let sparse = TestMovie(frameCount: 4, frameTimes: [0, 0.5, 3, 5.5], length: 6, keyframeInterval: 2)
        let movie = try await sparse.write(to: folder("a.mp4"))
        // Frame 1 is on screen at the start, frame 2 at the end.
        let result = try await Trimmer.trim(movie, keeping: seconds(2, 5), method: method, to: folder("b.mp4"))
        let offset = 2 - result.plan.keptRange.start.seconds
        #expect(try await Inspect.frameNumber(in: result.url, at: offset + 0.1) == 1)
        #expect(try await Inspect.frameNumber(in: result.url, at: offset + 1.5) == 2)
        #expect(abs(result.duration - 3 - offset) < 0.1)
    }

    @Test func keepsTracksAndRotation() async throws {
        let rotated = TestMovie(transform: CGAffineTransform(rotationAngle: .pi / 2), tones: TestMovie.micAndSystem)
        let movie = try await rotated.write(to: folder("a.mp4"))
        for method in TrimMethod.allCases {
            let result = try await Trimmer.trim(
                movie,
                keeping: seconds(1, 2),
                method: method,
                to: folder("\(method).mp4")
            )
            let info = try await MovieInfo.load(result.url)
            #expect(info.audioTrackCount == 2)
            #expect(info.displaySize == CGSize(width: 180, height: 320))
        }
    }

    @Test func trimmingATrimmedMovieAgain() async throws {
        let movie = try await TestMovie().write(to: folder("a.mp4"))
        let once = try await Trimmer.trim(movie, keeping: seconds(1, 3), to: folder("b.mp4"))
        let twice = try await Trimmer.trim(once.url, keeping: seconds(1.1, 1.5), to: folder("c.mp4"))
        #expect(try await Inspect.frames(in: twice.url).first?.number == 60)
    }

    @Test func rejectsEmptyRangesAndOverwritingTheSource() async throws {
        let movie = try await TestMovie(frameCount: 30).write(to: folder("a.mp4"))
        await #expect(throws: LibraryError.emptyRange) {
            try await Trimmer.plan(for: movie, keeping: seconds(5, 6))
        }
        await #expect(throws: LibraryError.destinationIsSource) {
            try await Trimmer.trim(movie, keeping: seconds(0, 0.5), to: movie)
        }
        #expect(try folder.contents == ["a.mp4"])
    }
}
