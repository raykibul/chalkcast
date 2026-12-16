import Foundation

/// Time from the start of the process until the app reacts to the user (spec section 11: less than 1 s).
@MainActor
enum LaunchTime {
    private(set) static var secondsUntilReady: TimeInterval?

    /// Call when everything has started; the run loop gets a turn before the clock stops.
    static func measure() {
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                guard let start = processStart() else { return }
                let seconds = Date.now.timeIntervalSince1970 - start
                secondsUntilReady = seconds
                log.notice("Ready \(seconds, format: .fixed(precision: 2), privacy: .public) s after launch")
            }
        }
    }

    /// In seconds since 1970.
    private static func processStart() -> TimeInterval? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_starttime
        return TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000
    }
}
