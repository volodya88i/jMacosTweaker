import Foundation

/// Notices a control loop that hangs. The loop reports before and after each step, and a second queue looks every
/// `interval` whether it still does.
///
/// It counts its own looks and reads no clock. While the Mac sleeps or the whole helper is held up, the looks stand still
/// like the loop does, so neither can be taken for a hang.
public final class Watchdog: @unchecked Sendable {
    public static let interval: TimeInterval = 3
    /// Looks without a report before the loop counts as hung, so 15 s.
    static let patience = 5
    /// For a step that is slow by nature. Listing every sensor took almost a minute at boot, with the system still starting.
    static let longPatience = 40

    private let lock = NSLock()
    private var allowed: Int?
    private var missed = 0

    public init() {}

    /// A step is about to run.
    public func begin(isLong: Bool) {
        set(allowed: isLong ? Self.longPatience : Self.patience)
    }

    /// The step is done. `expectsMore` is whether another one is due within seconds.
    public func end(expectsMore: Bool) {
        set(allowed: expectsMore ? Self.patience : nil)
    }

    /// True once the loop has been silent for too long.
    public func look() -> Bool {
        lock.withLock {
            guard let allowed else { return false }
            missed += 1
            return missed >= allowed
        }
    }

    private func set(allowed: Int?) {
        lock.withLock {
            self.allowed = allowed
            missed = 0
        }
    }
}
