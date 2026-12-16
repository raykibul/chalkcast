import AppKit
import CoreGraphics

/// Tells when nobody can be in front of the screen: the Mac sleeps, or the screen is locked.
@MainActor
final class SleepWatcher {
    private enum Reason { case sleep, lock }

    /// Set before `start`.
    var onChange: () -> Void = {}
    private(set) var isAway = false

    private let workspace: NotificationCenter
    private let session: NotificationCenter
    private let isLocked: @MainActor () -> Bool
    private var reasons: Set<Reason> = []
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// Tests pass centers of their own: the default `session` center reaches every process.
    init(
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        session: NotificationCenter = DistributedNotificationCenter.default(),
        isLocked: @escaping @MainActor () -> Bool = SleepWatcher.isScreenLocked
    ) {
        self.workspace = workspace
        self.session = session
        self.isLocked = isLocked
    }

    isolated deinit { stop() }

    func start() {
        observe(workspace, NSWorkspace.willSleepNotification) { $0.reasons.insert(.sleep) }
        observe(workspace, NSWorkspace.didWakeNotification) {
            $0.reasons.remove(.sleep)
            // The message about the lock can come after the one about waking up, or have been missed.
            if $0.isLocked() { $0.reasons.insert(.lock) } else { $0.reasons.remove(.lock) }
        }
        observe(session, .init("com.apple.screenIsLocked")) { $0.reasons.insert(.lock) }
        observe(session, .init("com.apple.screenIsUnlocked")) { $0.reasons.remove(.lock) }
    }

    func stop() {
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    /// For when the teacher does something, and so must be there.
    func noticePresence() {
        reasons = []
        report()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ change: @escaping @MainActor (SleepWatcher) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.report()
            }
        }
        observers.append((center, token))
    }

    private func report() {
        guard isAway == reasons.isEmpty else { return }
        isAway = !reasons.isEmpty
        onChange()
    }

    private static func isScreenLocked() -> Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
