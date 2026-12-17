import CameraKit
import Foundation
import ImageIO

/// Where the app gets its cameras from: the real ones, generated pictures in a sandbox, or a test's fakes.
struct CameraSystem: Sendable {
    /// Whether macOS has to allow the camera first.
    var needsPermission: Bool
    /// The connected cameras. Can be slow, so it runs off the main thread.
    var available: @Sendable () -> [CameraDevice]
    /// The list now and after every change.
    var updates: @Sendable () -> AsyncStream<[CameraDevice]>
    /// Nil means the system's default camera.
    var makeSource: @Sendable (String?, CameraResolution) -> any CameraFrameSource

    static let real = CameraSystem(
        needsPermission: true,
        available: CameraDevices.available,
        updates: {
            CameraDevices.includePhones()
            return CameraDevices.updates()
        },
        makeSource: { CaptureSessionFrameSource(deviceID: $0, resolution: $1) }
    )

    /// For sandboxed runs: a drawn figure and, because the background effects only recognize real people, a photo that
    /// comes with macOS.
    static let generated: CameraSystem = {
        var cameras = [CameraDevice(id: "figure", name: "Generated Camera", kind: .builtIn)]
        if FileManager.default.fileExists(atPath: photoPath) {
            cameras.append(CameraDevice(id: "photo", name: "Generated Camera with Photo", kind: .external))
        }
        return CameraSystem(
            needsPermission: false,
            available: { [cameras] in cameras },
            updates: { [cameras] in AsyncStream { $0.yield(cameras) } },
            makeSource: { id, resolution in
                let photo = id == "photo" ? BackgroundPicture.load(URL(filePath: photoPath)) : nil
                let isLarge = resolution == .hd1080
                return SyntheticFrameSource(
                    content: photo.map { .image($0) } ?? .figure,
                    width: isLarge ? 1920 : 1280,
                    height: isLarge ? 1080 : 720
                )
            }
        )
    }()

    private static let photoPath =
        "/System/Library/Templates/Data/Library/Application Support/Apple/Photos/Print Products/Previews/PictureCard-FoldedCard_Preview.pppreview/Contents/Resources/PictureCard-FoldedCard-V_6EC58F71-D40D-4DE9-A51E-2E44CA508C7D.png"
}

/// Reading and keeping the teacher's own background picture.
enum BackgroundPicture {
    struct Unreadable: Error {}

    /// The camera picture is at most 1920 x 1080, so more than this would only cost memory.
    private static let maximumSide = 1920

    static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Copies the picture into `folder`, replacing the one chosen before. With a copy it does not matter what happens to
    /// the original, and macOS does not ask for access to Desktop or Documents at the next launch.
    static func keep(_ original: URL, in folder: URL) throws -> URL {
        guard let image = load(original) else { throw Unreadable() }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        // A new name each time, so that a change is a change of the setting.
        let copy = folder.appending(path: "\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(copy as CFURL, "public.jpeg" as CFString, 1, nil) else {
            throw Unreadable()
        }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw Unreadable() }
        for file in old { try? files.removeItem(at: file) }
        return copy
    }
}
