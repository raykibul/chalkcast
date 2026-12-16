import AVFoundation
import ImageIO
import Testing

@testable import LibraryKit

@Suite(.serialized) struct ThumbnailGeneratorTests {
    private let folder: TemporaryFolder

    init() throws { folder = try TemporaryFolder() }

    private func image(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    @Test func skipsABlankStart() async throws {
        // One keyframe only: jumping to it would show the blank start again.
        let movie = try await TestMovie(keyframeInterval: 1_000, blankFrames: 40).write(to: folder("a.mp4"))
        let url = try await ThumbnailGenerator.thumbnail(for: movie, in: folder("cache"))
        #expect(ThumbnailGenerator.isBlank(try image(url)) == false)
    }

    @Test func allBlankStillGivesAPicture() async throws {
        let movie = try await TestMovie(blankFrames: 90).write(to: folder("a.mp4"))
        let url = try await ThumbnailGenerator.thumbnail(for: movie, in: folder("cache"))
        #expect(ThumbnailGenerator.isBlank(try image(url)))
    }

    @Test func shortMovieWithALatePicture() async throws {
        let movie = try await TestMovie(frameCount: 3, frameTimes: [0.25, 0.3, 0.35], length: 0.4)
            .write(to: folder("a.mp4"))
        let url = try await ThumbnailGenerator.thumbnail(for: movie, in: folder("cache"))
        #expect(ThumbnailGenerator.isBlank(try image(url)) == false)
    }

    @Test func uprightAndWithinTheSizeLimit() async throws {
        let movie = try await TestMovie(
            size: CGSize(width: 640, height: 360),
            frameCount: 5,
            transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 360, ty: 0)
        ).write(to: folder("a.mp4"))
        let picture = try image(
            try await ThumbnailGenerator.thumbnail(for: movie, in: folder("cache"), maxPixelSize: 320)
        )
        #expect((picture.width, picture.height) == (180, 320))
    }

    @Test func reusesTheCacheAfterARename() async throws {
        let movie = try await TestMovie(frameCount: 5).write(to: folder("a.mp4"))
        let first = try await ThumbnailGenerator.thumbnail(for: movie, in: folder("cache"))
        try Data("marker".utf8).write(to: first)
        try FileManager.default.moveItem(at: movie, to: folder("b.mp4"))
        let second = try await ThumbnailGenerator.thumbnail(for: folder("b.mp4"), in: folder("cache"))
        #expect(second == first)
        #expect(try Data(contentsOf: second) == Data("marker".utf8))
    }
}
