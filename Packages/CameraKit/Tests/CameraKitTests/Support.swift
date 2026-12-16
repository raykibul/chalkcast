import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Synchronization

@testable import CameraKit

struct Pixel: Equatable, CustomStringConvertible {
    var red: Int
    var green: Int
    var blue: Int
    var alpha = 255

    static let clear = Pixel(red: 0, green: 0, blue: 0, alpha: 0)

    var description: String { "rgba(\(red), \(green), \(blue), \(alpha))" }

    func isClose(to other: Pixel, tolerance: Int = 3) -> Bool {
        abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
            && abs(blue - other.blue) <= tolerance && abs(alpha - other.alpha) <= tolerance
    }
}

/// Coordinates count from the top left, as in memory.
func pixel(_ buffer: CVPixelBuffer, _ x: Int, _ y: Int) -> Pixel {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    let start = y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
    return Pixel(
        red: Int(bytes[start + 2]),
        green: Int(bytes[start + 1]),
        blue: Int(bytes[start]),
        alpha: Int(bytes[start + 3])
    )
}

func picture(width: Int = 320, height: Int = 180, _ color: (Int, Int) -> Pixel) -> CVPixelBuffer {
    let buffer = PixelBuffers.make(width: width, height: height)!
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let start = y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
            let value = color(x, y)
            bytes[start] = UInt8(value.blue)
            bytes[start + 1] = UInt8(value.green)
            bytes[start + 2] = UInt8(value.red)
            bytes[start + 3] = UInt8(value.alpha)
        }
    }
    return buffer
}

func maskBuffer(width: Int = 320, height: Int = 180, _ value: (Int, Int) -> UInt8) -> CVPixelBuffer {
    let buffer = MaskSmoother.makeMask(width: width, height: height)!
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width { bytes[y * CVPixelBufferGetBytesPerRow(buffer) + x] = value(x, y) }
    }
    return buffer
}

func maskValue(_ buffer: CVPixelBuffer?, _ x: Int, _ y: Int) -> Int? {
    guard let buffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let bytes = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
    return Int(bytes[y * CVPixelBufferGetBytesPerRow(buffer) + x])
}

/// Answers with a fixed mask and counts how often it is asked.
final class FakeSegmenter: PersonSegmenting {
    struct Failure: Error {}

    var usesFastQuality = false
    var result: Result<CVPixelBuffer?, Failure>
    private(set) var calls = 0

    init(_ mask: CVPixelBuffer?) { result = .success(mask) }

    func mask(for picture: CVPixelBuffer) throws -> CVPixelBuffer? {
        calls += 1
        return try result.get()
    }
}

/// Collects values from any thread and lets a test wait for them.
final class Recorder<Value: Sendable>: Sendable {
    private let storage = Mutex<[Value]>([])
    var values: [Value] { storage.withLock { $0 } }
    func append(_ value: Value) { storage.withLock { $0.append(value) } }
}

/// Waits until `condition` holds; false after the timeout, which is generous for busy machines.
func eventually(
    timeout: Duration = .seconds(20),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now > deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}
