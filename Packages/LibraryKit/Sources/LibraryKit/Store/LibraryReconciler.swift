import Foundation

/// Decides which file on disk belongs to which record. Pure apart from the fingerprints it asks for.
struct LibraryReconciler {
    struct Known: Sendable {
        var id: UUID
        var path: String
        var identity: String
        var fingerprint: String
        var size: Int64
    }

    struct Outcome {
        var matches: [UUID: FileFacts] = [:]
        var unclaimed: [FileFacts] = []
    }

    /// Goes from the strongest evidence to the weakest, each step for all records before the next, so that a record
    /// never takes a file that belongs more clearly to another one.
    static func match(_ known: [Known], with files: [FileFacts], fingerprint: (FileFacts) -> String?) -> Outcome {
        var outcome = Outcome()
        var open = known
        var files = files
        var fingerprints: [String: String?] = [:]

        func sameContent(_ record: Known, _ file: FileFacts) -> Bool {
            guard record.size == file.size else { return false }
            let found = fingerprints[file.path] ?? fingerprint(file)
            fingerprints[file.path] = .some(found)
            return found == record.fingerprint
        }
        func claim(where belongs: (Known, FileFacts) -> Bool) {
            open.removeAll { record in
                guard let index = files.firstIndex(where: { belongs(record, $0) }) else { return false }
                outcome.matches[record.id] = files.remove(at: index)
                return true
            }
        }

        // Where it was.
        claim { $0.identity == $1.identity && $0.path == $1.path }
        // Renamed or moved. The content check is for disks that reuse file numbers.
        claim { $0.identity == $1.identity && sameContent($0, $1) }
        // Copied back or restored from a backup, perhaps under another name.
        claim { $0.path == $1.path && sameContent($0, $1) }
        claim { sameContent($0, $1) }
        // Edited in another app that saved a new file over it.
        claim { $0.path == $1.path }

        outcome.unclaimed = files
        return outcome
    }
}
