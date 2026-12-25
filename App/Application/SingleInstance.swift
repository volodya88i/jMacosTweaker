import AppKit

/// Two copies, say one on the disk image and one in Applications, would fight over the menu bar, the helper and the
/// settings. The later one hands over to the earlier one and quits. Only a copy from before the app was called Gliese makes
/// way for this one: whoever opens the new app does not want the old one back.
@MainActor
enum SingleInstance {
    struct Copy {
        var pid: pid_t
        var launched: Date?
    }

    nonisolated static func isEarlier(_ other: Copy, than own: Copy) -> Bool {
        if let theirs = other.launched, let mine = own.launched, theirs != mine { return theirs < mine }
        return other.pid < own.pid
    }

    nonisolated static func hasFormerName(_ bundle: URL?) -> Bool { bundle?.lastPathComponent == "jMacosTweaker.app" }

    /// Asks it to quit, which hands fans and charging back, and waits a moment longer than it may take for that.
    private static func quits(_ copy: NSRunningApplication) -> Bool {
        guard copy.terminate() else { return false }
        for _ in 0..<50 {
            if kill(copy.processIdentifier, 0) != 0 { return true }
            usleep(100_000)
        }
        return false
    }

    /// Call before anything starts. Returns once the earlier copy was asked to show its window.
    static func handOverToEarlierCopy() -> Bool {
        #if DEBUG
        // A measurement or snapshot run beside the installed copy.
        if CommandLine.arguments.contains("--settings-suite") { return false }
        #endif
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let own = Copy(pid: ProcessInfo.processInfo.processIdentifier, launched: NSRunningApplication.current.launchDate)
        let earlier = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            !$0.isTerminated && $0.processIdentifier != own.pid && isEarlier(Copy(pid: $0.processIdentifier, launched: $0.launchDate), than: own)
        }
        guard let earlier, let url = earlier.bundleURL else { return false }
        if hasFormerName(url), !hasFormerName(Bundle.main.bundleURL), quits(earlier) { return false }
        // Opening a running app sends it the same request as a click in Finder, and it shows its window.
        let asked = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in asked.signal() }
        _ = asked.wait(timeout: .now() + 5)
        return true
    }
}
