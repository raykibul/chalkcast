import Testing

@testable import AppShell

@MainActor
@Suite struct AppStateTests {
    @Test func drawShortcutTogglesBetweenDrawAndPointer() {
        let state = AppState()
        state.toggleDrawPointer()
        #expect(state.annotationMode == .draw)
        state.toggleDrawPointer()
        #expect(state.annotationMode == .pointer)
        state.toggleDrawPointer()
        #expect(state.annotationMode == .draw)
    }

    @Test func recordingHappyPath() {
        let state = AppState()
        for phase in [
            RecordingPhase.preparing, .countdown, .recording, .paused, .recording, .finalizing, .notRecording,
        ] {
            #expect(state.transitionRecording(to: phase))
        }
    }

    @Test func invalidTransitionIsRejected() {
        let state = AppState()
        #expect(!state.transitionRecording(to: .recording))
        #expect(state.recordingPhase == .notRecording)
    }

    @Test func recordingRunsInAnyAnnotationMode() {
        let state = AppState()
        state.transitionRecording(to: .preparing)
        state.toggleDrawPointer()
        #expect(state.recordingPhase == .preparing)
        #expect(state.annotationMode == .draw)
    }
}
