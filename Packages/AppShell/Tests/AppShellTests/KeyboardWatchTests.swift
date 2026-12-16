import AppKit
import SwiftUI
import Testing

@testable import AppShell

/// The windows stay off the screen; the notifications are sent by hand.
@MainActor
@Suite(.serialized) struct KeyboardWatchTests {
    private let canvas = CanvasPanel(covering: CGRect(x: 0, y: 0, width: 10, height: 10), level: .normal)
    private let other = FloatingPanel(level: .normal, content: EmptyView())

    private func becomesKey(_ window: NSWindow) {
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
    }

    @Test func canvasWithTheKeyboardPasses() {
        #expect(KeyboardWatch().result(now: canvas) == .canvasHasIt)
    }

    @Test func canvasThatNeverGotTheKeyboardFails() {
        #expect(KeyboardWatch().result(now: nil) == .canvasNeverHadIt)
    }

    @Test func canvasThatLostTheKeyboardToAnotherAppIsNoFailure() {
        let watch = KeyboardWatch()
        becomesKey(canvas)
        #expect(watch.result(now: nil) == .otherAppTookIt)
    }

    @Test func keyboardTakenByAWindowOfOursFails() {
        let watch = KeyboardWatch()
        becomesKey(canvas)
        becomesKey(other)
        #expect(watch.result(now: other) == .canvasNeverHadIt)
        #expect(watch.result(now: nil) == .canvasNeverHadIt)
    }
}
