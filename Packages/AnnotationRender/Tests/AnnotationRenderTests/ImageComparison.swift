import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pixels of an image as premultiplied sRGB, blue first.
struct Pixels {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init(_ image: CGImage) {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )
            context?.setBlendMode(.copy)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// Blue, green, red and alpha of one pixel.
    subscript(x: Int, y: Int) -> [Int] { (0..<4).map { Int(bytes[(y * width + x) * 4 + $0]) } }

    /// The smallest box around all pixels that are not transparent.
    var inkBox: CGRect {
        var box = CGRect.null
        for y in 0..<height {
            for x in 0..<width where bytes[(y * width + x) * 4 + 3] > 100 {
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return box
    }
}

struct Difference: CustomStringConvertible {
    /// Mean channel difference over the pixels painted in either image, 0...255.
    var mean = 0.0
    /// Share of those pixels that are clearly different.
    var outliers = 0.0
    var description: String { "mean \(mean), outliers \(outliers)" }

    /// Nil if the sizes differ.
    init?(_ first: Pixels, _ second: Pixels) {
        guard first.width == second.width, first.height == second.height else { return nil }
        var painted = 0
        var sum = 0
        var different = 0
        for start in stride(from: 0, to: first.bytes.count, by: 4) {
            guard first.bytes[start + 3] > 0 || second.bytes[start + 3] > 0 else { continue }
            painted += 1
            var largest = 0
            for index in start..<(start + 4) {
                let delta = abs(Int(first.bytes[index]) - Int(second.bytes[index]))
                sum += delta
                largest = max(largest, delta)
            }
            if largest > 72 { different += 1 }
        }
        guard painted > 0 else { return }
        mean = Double(sum) / Double(painted * 4)
        outliers = Double(different) / Double(painted)
    }
}

enum References {
    private static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "References")

    static func load(_ name: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(folder.appending(path: name + ".png") as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Set RECORD_SNAPSHOTS=1 to write new references, then look at them before committing.
    static var isRecording: Bool { ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "1" }

    static func save(_ image: CGImage, _ name: String) {
        let url = folder.appending(path: name + ".png") as CFURL
        guard let file = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
}
