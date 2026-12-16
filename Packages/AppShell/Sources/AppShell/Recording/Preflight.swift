import Foundation
import PlatformKit

/// Something that keeps a recording from starting.
enum PreflightProblem: Equatable, Identifiable {
    case screenRecording
    /// `canAsk`: macOS has not asked yet, so a button can bring up its question.
    case microphoneAccess(canAsk: Bool)
    case noMicrophone
    /// As above, for the camera.
    case cameraAccess(canAsk: Bool)
    case noCamera
    case driveMissing
    case folderNotWritable
    case diskFull(freeBytes: Int64)

    var id: String {
        switch self {
        case .screenRecording: "screen"
        case .microphoneAccess, .noMicrophone: "microphone"
        case .cameraAccess, .noCamera: "camera"
        case .driveMissing, .folderNotWritable, .diskFull: "storage"
        }
    }

    /// Recording without sound is better than no lesson, but only if the teacher says so.
    var isAboutMicrophone: Bool { id == "microphone" }
}

/// The checks before every recording (spec 4, 6.6, 9.1).
enum Preflight {
    /// Where the picture comes from, and what is known about it.
    enum Picture: Equatable {
        case screen
        /// `isAllowed` is also true for generated cameras, which need no permission.
        case camera(isAllowed: Bool, isConnected: Bool)
    }

    @MainActor
    static func problems(
        permissions: PermissionsManager,
        picture: Picture = .screen,
        folder: URL,
        wantsMicrophone: Bool,
        hasMicrophone: Bool,
        freeBytes: @escaping @Sendable (URL) throws -> Int64
    ) async -> [PreflightProblem] {
        permissions.refresh()
        var problems: [PreflightProblem] = []
        switch picture {
        case .screen:
            if permissions.status(for: .screenRecording) != .granted { problems.append(.screenRecording) }
        case .camera(isAllowed: false, _):
            problems.append(.cameraAccess(canAsk: permissions.status(for: .camera) == .notDetermined))
        case .camera(isAllowed: true, let isConnected):
            if !isConnected { problems.append(.noCamera) }
        }
        if wantsMicrophone {
            switch permissions.status(for: .microphone) {
            case .granted: if !hasMicrophone { problems.append(.noMicrophone) }
            case .notDetermined: problems.append(.microphoneAccess(canAsk: true))
            case .denied: problems.append(.microphoneAccess(canAsk: false))
            }
        }
        if let storage = await storageProblem(folder: folder, freeBytes: freeBytes) { problems.append(storage) }
        return problems
    }

    /// Off the main actor: a sleeping disk or a file server can take seconds to answer.
    nonisolated static func storageProblem(
        folder: URL,
        freeBytes: @Sendable (URL) throws -> Int64
    ) async -> PreflightProblem? {
        let free: Int64
        do {
            // First of all: creating the folder of a missing drive would put it on the startup disk.
            free = try freeBytes(folder)
        } catch DiskSpaceError.volumeMissing {
            return .driveMissing
        } catch {
            return .folderNotWritable
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return .folderNotWritable
        }
        guard access(folder.path, W_OK) == 0 else { return .folderNotWritable }
        return DiskSpaceMonitor.canStartRecording(freeBytes: free) ? nil : .diskFull(freeBytes: free)
    }
}
