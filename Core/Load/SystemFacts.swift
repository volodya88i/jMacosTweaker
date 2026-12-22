import Darwin
import Foundation

/// Small facts about the running system. Cheap enough to read while drawing.
public enum SystemFacts {
    /// Average number of runnable threads over the last 1, 5 and 15 minutes.
    public static func loadAverage() -> [Double] {
        var values = [Double](repeating: 0, count: 3)
        return getloadavg(&values, 3) == 3 ? values : []
    }

    /// Since the last restart, sleep included.
    public static func uptime(now: Date = Date()) -> TimeInterval? {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return nil }
        return max(now.timeIntervalSince1970 - Double(boot.tv_sec), 0)
    }
}
