import AVFoundation
import CoreGraphics
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import StudioKit

struct StudioLayoutTests {
    @Test func aSmallerPictureIsScaledUpAndCentred() {
        let transform = StudioComposition.fit(
            CGSize(width: 960, height: 960),
            .identity,
            into: CGSize(width: 1920, height: 1080)
        )
        let placed = CGRect(x: 0, y: 0, width: 960, height: 960).applying(transform)
        #expect(placed == CGRect(x: 420, y: 0, width: 1080, height: 1080))
    }

    @Test func aTurnedMovieIsShownUpright() {
        // A portrait movie from a phone is stored landscape with a quarter turn.
        let turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let frame = CGSize(width: 1920, height: 1080)
        let transform = StudioComposition.fit(CGSize(width: 1920, height: 1080), turn, into: frame)
        let placed = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(transform)
        #expect(abs(placed.height - 1080) < 0.01)
        #expect(abs(placed.width - 1080 * 1080 / 1920) < 0.01)
        #expect(abs(placed.midX - 960) < 0.01)
    }

    @Test func theFrameComesFromTheFirstMovie() {
        func placement(_ width: CGFloat, _ height: CGFloat, isMovie: Bool) -> StudioComposition.Placement {
            .init(time: .zero, size: CGSize(width: width, height: height), transform: .identity, isMovie: isMovie)
        }
        let placements = [placement(800, 801, isMovie: false), placement(2880, 1800, isMovie: true)]
        #expect(StudioComposition.renderSize(for: placements) == CGSize(width: 2880, height: 1800))
        #expect(StudioComposition.renderSize(for: [placements[0]]) == CGSize(width: 800, height: 802))
    }
}

@Suite(.serialized) @MainActor
struct StudioRenderTests {
    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(
            path: "StudioKitTests-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// A plain picture as a PNG file.
    private func writePicture(named name: String, width: Int, height: Int) throws -> URL {
        let url = folder.appending(path: name)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func picturesBecomeAMovieOfTheRightLength() async throws {
        let renderer = StudioRenderer(cacheFolder: folder.appending(path: "cache"))
        defer { renderer.removeCache() }
        let first = try writePicture(named: "a.png", width: 640, height: 360)
        let second = try writePicture(named: "b.png", width: 300, height: 500)
        let timeline = StudioTimeline(clips: [
            .image(url: first, title: "a", duration: 2), .image(url: second, title: "b", duration: 1.5),
        ])

        let render = try await renderer.preview(timeline)
        #expect(render.renderSize == CGSize(width: 640, height: 360))
        let covered = render.videoComposition.instructions.first?.timeRange.duration.seconds ?? 0
        #expect(abs(covered - 3.5) < 0.05)

        let output = folder.appending(path: "out.mp4")
        try await renderer.save(timeline, to: output)
        let saved = try await Self.facts(of: output)
        #expect(abs(saved.seconds - 3.5) < 0.1)
        #expect(saved.videoTracks == 1)
        try? FileManager.default.removeItem(at: folder)
    }

    private nonisolated static func facts(of movie: URL) async throws -> (seconds: Double, videoTracks: Int) {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration)
        return (duration.seconds, try await asset.loadTracks(withMediaType: .video).count)
    }

    @Test func aMissingPictureIsNamed() async throws {
        let renderer = StudioRenderer(cacheFolder: folder.appending(path: "cache"))
        defer { renderer.removeCache() }
        let timeline = StudioTimeline(clips: [.image(url: folder.appending(path: "gone.png"), title: "Gone")])
        await #expect(throws: StudioError.unreadableImage("Gone")) { _ = try await renderer.preview(timeline) }
        try? FileManager.default.removeItem(at: folder)
    }
}
