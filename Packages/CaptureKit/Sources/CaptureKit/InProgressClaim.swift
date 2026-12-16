import Darwin
import Foundation
import Synchronization

/// The right to write, convert or delete one in-progress `.mov`. Recovery in any process leaves a claimed file alone.
///
/// The claim is an advisory lock on a hidden file next to the movie, which the system drops when the process dies. It is
/// not on the movie itself, whose descriptor belongs to AVAssetWriter.
final class InProgressClaim: Sendable {
    /// Claims of this process. Also covers volumes that know no locks.
    private static let own = Mutex<Set<String>>([])

    private let key: String
    private let lockPath: String
    /// nil once released, and -1 on volumes without locks.
    private let descriptor: Mutex<Int32?>

    /// Returns nil when somebody else has the file.
    static func claim(_ movie: URL) -> InProgressClaim? {
        let key = key(movie)
        guard own.withLock({ $0.insert(key).inserted }) else { return nil }
        let path = lockPath(movie)
        // More than one try, because another process may be looking at the lock just now.
        for _ in 0..<5 {
            let file = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard file >= 0 else { return InProgressClaim(key: key, lockPath: path, descriptor: -1) }
            if flock(file, LOCK_EX | LOCK_NB) == 0 {
                // The previous owner may have deleted the file between our two calls.
                if isFile(file, at: path) { return InProgressClaim(key: key, lockPath: path, descriptor: file) }
                close(file)
                continue
            }
            let isTaken = errno == EWOULDBLOCK
            close(file)
            guard isTaken else { return InProgressClaim(key: key, lockPath: path, descriptor: -1) }
            usleep(2000)
        }
        _ = own.withLock { $0.remove(key) }
        return nil
    }

    static func isClaimed(_ movie: URL) -> Bool {
        if own.withLock({ $0.contains(key(movie)) }) { return true }
        let file = open(lockPath(movie), O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        return flock(file, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    private init(key: String, lockPath: String, descriptor: Int32) {
        self.key = key
        self.lockPath = lockPath
        self.descriptor = Mutex(descriptor)
    }

    deinit { release() }

    /// Call when the movie is gone from the folder or may be recovered by others. Safe to call more than once.
    func release() {
        descriptor.withLock { descriptor in
            guard let file = descriptor else { return }
            if file >= 0 {
                unlink(lockPath)
                close(file)
            }
            descriptor = nil
            _ = Self.own.withLock { $0.remove(key) }
        }
    }

    static func lockPath(_ movie: URL) -> String {
        let name = ".\(movie.deletingPathExtension().lastPathComponent).lock"
        return movie.deletingLastPathComponent().appending(path: name).path
    }

    private static func isFile(_ file: Int32, at path: String) -> Bool {
        var opened = stat()
        var current = stat()
        return fstat(file, &opened) == 0 && stat(path, &current) == 0 && opened.st_ino == current.st_ino
    }

    /// The same for every way to write the folder's path, such as /var and /private/var.
    private static func key(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path
        let resolved = realpath(folder, nil)
        defer { free(resolved) }
        return (resolved.map { String(cString: $0) } ?? folder) + "/" + url.lastPathComponent
    }
}
