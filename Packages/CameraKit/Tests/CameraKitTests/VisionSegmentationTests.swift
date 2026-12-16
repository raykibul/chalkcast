import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import Testing

@testable import CameraKit

/// Photos of people that Apple ships with macOS and the iOS Simulator. They are read in place, never copied, and the
/// tests that need them are skipped where they do not exist.
enum SystemPhoto {
    /// A card from Photos' print products, on every Mac: a girl in the middle, a landscape on both sides.
    static let card =
        "/System/Library/Templates/Data/Library/Application Support/Apple/Photos/Print Products/Previews/PictureCard-FoldedCard_Preview.pppreview/Contents/Resources/PictureCard-FoldedCard-V_6EC58F71-D40D-4DE9-A51E-2E44CA508C7D.png"

    /// A selfie from the iOS Simulator runtime, if one is installed.
    static var selfie: String? {
        let volumes = "/Library/Developer/CoreSimulator/Volumes"
        let runtimes = "Library/Developer/CoreSimulator/Profiles/Runtimes"
        let photo =
            "Contents/Resources/RuntimeRoot/System/Library/PrivateFrameworks/CameraUI.framework/SmartStylesOnboarding/StylesOnboarding_CN_4.HEIC"
        for volume in (try? FileManager.default.contentsOfDirectory(atPath: volumes)) ?? [] {
            let folder = "\(volumes)/\(volume)/\(runtimes)"
            for runtime in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
                let path = "\(folder)/\(runtime)/\(photo)"
                if FileManager.default.fileExists(atPath: path) { return path }
            }
        }
        return nil
    }

    static func load(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func frame(_ path: String) -> CVPixelBuffer? {
        load(path).flatMap { SyntheticFrameSource(content: .image($0)).makeFrame(index: 0, time: .zero)?.pixelBuffer }
    }
}

struct VisionSegmentationTests {
    @Test(
        .enabled(if: FileManager.default.fileExists(atPath: SystemPhoto.card)),
        arguments: [SegmentationQuality.balanced, .fast]
    )
    func cutsOutAPersonInARealPhoto(quality: SegmentationQuality) throws {
        let photo = try #require(SystemPhoto.frame(SystemPhoto.card))
        let processor = FrameProcessor(segmenter: VisionPersonSegmenter())
        let output = processor.process(photo, settings: .init(effect: .remove, quality: quality))
        let result = try #require(output.pixelBuffer)
        // Forehead, chin, sweater.
        for (x, y) in [(540, 100), (540, 230), (480, 600)] {
            #expect(pixel(result, x, y).isClose(to: pixel(photo, x, y)), "person at \(x), \(y)")
        }
        // White card left and right, landscape above the shoulders.
        for (x, y) in [(100, 360), (1200, 360), (320, 100), (860, 100)] {
            #expect(pixel(result, x, y) == .clear, "background at \(x), \(y)")
        }
    }

    @Test(.enabled(if: SystemPhoto.selfie != nil)) func cutsOutASelfie() throws {
        let photo = try #require(SystemPhoto.selfie.flatMap(SystemPhoto.frame))
        let processor = FrameProcessor(segmenter: VisionPersonSegmenter())
        let result = try #require(processor.process(photo, settings: .init(effect: .remove)).pixelBuffer)
        for (x, y) in [(520, 150), (500, 600), (900, 690)] {
            #expect(pixel(result, x, y).isClose(to: pixel(photo, x, y)), "person at \(x), \(y)")
        }
        for (x, y) in [(50, 100), (1200, 100), (1000, 300), (60, 600)] {
            #expect(pixel(result, x, y) == .clear, "background at \(x), \(y)")
        }
    }

    @Test func anEmptyRoomGivesNothing() throws {
        let room = try #require(SyntheticFrameSource(content: .emptyRoom).makeFrame(index: 0, time: .zero))
        let processor = FrameProcessor(segmenter: VisionPersonSegmenter())
        let result = try #require(processor.process(room.pixelBuffer, settings: .init(effect: .remove)).pixelBuffer)
        for y in stride(from: 0, to: 720, by: 40) {
            for x in stride(from: 0, to: 1280, by: 40) { #expect(pixel(result, x, y) == .clear) }
        }
    }
}

/// Run with `CAMERAKIT_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter Benchmark`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["CAMERAKIT_BENCHMARK"] != nil), .serialized)
struct Benchmark {
    @Test(arguments: [
        BackgroundEffect.none, .blur(strength: 0.5), .blur(strength: 1), .remove,
        .replace(.color(red: 0, green: 0.5, blue: 1)), .replace(.builtIn(.bookshelf)),
    ])
    func timePerFrame(effect: BackgroundEffect) throws {
        let photo = try #require(SystemPhoto.frame(SystemPhoto.selfie ?? SystemPhoto.card))
        for quality in effect.needsMask ? [SegmentationQuality.balanced, .fast] : [.balanced] {
            let processor = FrameProcessor(segmenter: VisionPersonSegmenter())
            var times: [Double] = []
            for index in 0..<330 {
                let duration = autoreleasepool {
                    processor.process(photo, settings: .init(effect: effect, quality: quality)).duration
                }
                if index >= 30 { times.append(duration / .milliseconds(1)) }
            }
            times.sort()
            let numbers = [times[150], times.reduce(0, +) / 300, times[285]].map { String(format: "%.1f", $0) }
            print("\(effect), \(quality): median \(numbers[0]) ms, mean \(numbers[1]) ms, p95 \(numbers[2]) ms")
        }
    }
}
