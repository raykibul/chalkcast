import AppKit
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// Takes still pictures with the same targets and the same windows as a recording.
public enum Screenshotter {
    /// A picture of `target` in full resolution. Of this app, only `visibleWindowIDs` are in it. Throws
    /// `RecordingError`; never asks for permission. A window for which none are given is taken by itself, so it may be
    /// partly off the screen.
    public static func capture(
        _ target: CaptureTarget,
        visibleWindowIDs: [CGWindowID] = [],
        showsCursor: Bool = false
    ) async throws -> CGImage {
        let picture: CapturePicture
        if case .window(let id) = target, visibleWindowIDs.isEmpty {
            picture = try await CapturePicture(windowAlone: id)
        } else {
            picture = try await CapturePicture(target: target, visibleWindowIDs: visibleWindowIDs)
        }
        let settings = SCStreamConfiguration()
        settings.width = Int(picture.pixelSize.width)
        settings.height = Int(picture.pixelSize.height)
        if let sourceRect = picture.sourceRect { settings.sourceRect = sourceRect }
        if let layout = picture.windowLayout(in: picture.pixelSize) {
            settings.destinationRect = layout.destinationRect
        }
        settings.showsCursor = showsCursor
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: picture.filter, configuration: settings)
        } catch {
            throw RecordingError.screenshotFailed
        }
    }

    /// Saves "YYYY-MM-DD HH.mm – title.png" in `folder`, numbered if that exists, and returns where.
    public static func save(_ image: CGImage, to folder: URL, title: String = "Screenshot") throws -> URL {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: ".\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: file) }
            try pngData(image).write(to: file)
            return try RecordingFiles.move(
                file,
                into: folder,
                baseName: RecordingFiles.baseName(title: title, date: Date())
            )
        } catch let error as RecordingError {
            throw error
        } catch {
            throw RecordingError.folderNotWritable
        }
    }

    /// Puts the picture on the clipboard as PNG.
    public static func copy(_ image: CGImage, to pasteboard: NSPasteboard = .general) throws {
        let data = try pngData(image)
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
    }

    static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw RecordingError.screenshotFailed }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RecordingError.screenshotFailed }
        return data as Data
    }
}
