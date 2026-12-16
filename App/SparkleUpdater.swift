import AppShell
import Foundation
import Sparkle

/// Updates with Sparkle, which reads feed and key from Info.plist. Background checks never open a window: the app
/// may be on a projector in front of a class. They only change the menu item, and choosing it shows the update.
@MainActor
final class SparkleUpdater: NSObject, AppUpdater {
    private weak var delegate: (any AppUpdaterDelegate)?
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: self,
        userDriverDelegate: self
    )

    func start(delegate: any AppUpdaterDelegate) throws {
        self.delegate = delegate
        try controller.updater.start()
    }

    func checkForUpdates() { controller.updater.checkForUpdates() }

    func checkInBackground() { controller.updater.checkForUpdatesInBackground() }

    var checksAutomatically: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }
}

extension SparkleUpdater: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard delegate?.allowsUpdateChecks == true else {
            if updateCheck == .updatesInBackground { delegate?.updateCheckWasPutOff() }
            throw CocoaError(
                .userCancelled,
                userInfo: [NSLocalizedDescriptionKey: "Chalkcast does not check for updates while recording."]
            )
        }
    }
}

extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool { false }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        if !handleShowingUpdate { delegate?.updateFound(version: update.displayVersionString) }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        delegate?.updateFound(version: nil)
    }

    func standardUserDriverWillFinishUpdateSession() { delegate?.updateFound(version: nil) }
}
