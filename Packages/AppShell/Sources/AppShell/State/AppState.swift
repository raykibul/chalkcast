import Observation
import os

let log = Logger(subsystem: "com.raykibul.chalkcast", category: "AppShell")

/// Annotation mode (spec section 4).
public enum AnnotationMode: Equatable, Sendable {
    case idle
    case draw
    case pointer
}

/// Recording lifecycle (spec section 4). Runs in parallel with `AnnotationMode`.
public enum RecordingPhase: Equatable, Sendable {
    case notRecording
    case preparing
    case countdown
    case recording
    case paused
    case finalizing

    public func canTransition(to next: RecordingPhase) -> Bool {
        switch (self, next) {
        case (.notRecording, .preparing),
            (.preparing, .countdown), (.preparing, .recording), (.preparing, .notRecording),
            (.countdown, .recording), (.countdown, .notRecording),
            (.recording, .paused), (.recording, .finalizing), (.recording, .notRecording),
            (.paused, .recording), (.paused, .finalizing), (.paused, .notRecording),
            (.finalizing, .notRecording):
            true
        default:
            false
        }
    }
}

/// Single source of truth for the two mode machines. Owns no windows or services.
@MainActor
@Observable
public final class AppState {
    public private(set) var annotationMode: AnnotationMode = .idle
    public private(set) var recordingPhase: RecordingPhase = .notRecording

    public init() {}

    /// The global draw shortcut: idle and pointer enter draw; draw goes to pointer.
    public func toggleDrawPointer() {
        annotationMode = annotationMode == .draw ? .pointer : .draw
    }

    public func setAnnotationMode(_ mode: AnnotationMode) {
        annotationMode = mode
    }

    /// Returns false, leaving the phase unchanged, when the transition is not allowed.
    @discardableResult
    public func transitionRecording(to next: RecordingPhase) -> Bool {
        guard recordingPhase.canTransition(to: next) else {
            log.error("Rejected recording transition")
            return false
        }
        recordingPhase = next
        return true
    }
}
