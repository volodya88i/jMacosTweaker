import Darwin
import Foundation

/// Keeps an app's processes on the efficiency cores by giving them the background priority macOS uses for its own
/// housekeeping. Measured on Mac16,8 with macOS 27.3: four busy processes took 41% of the P-cores, 1% with this on, and 41%
/// again after it was taken off. Works only on the user's own processes, and needs no special rights.
public enum EfficiencyCores {
    /// Whether an executable lies inside the app's bundle.
    public static func belongs(_ executable: String, to bundle: String) -> Bool {
        let folder = bundle.hasSuffix("/") ? bundle : bundle + "/"
        return bundle.hasSuffix(".app") && executable.hasPrefix(folder)
    }

    private typealias Responsibility = @convention(c) (pid_t) -> pid_t
    /// Private but long there: who macOS holds responsible for a process, as Activity Monitor groups them. Safari's web
    /// pages run from a system framework, and only this says they are Safari's.
    private static let responsibility: Responsibility? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsibility.self) }

    /// Nil where macOS does not tell.
    static func responsible(for pid: pid_t) -> pid_t? {
        guard let responsibility else { return nil }
        let owner = responsibility(pid)
        return owner > 0 ? owner : nil
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// A process belongs to a bundle it runs from, or else to the bundle of the app responsible for it.
    static func grouped(
        _ pids: [pid_t], into bundles: Set<String>, path: (pid_t) -> String?, responsible: (pid_t) -> pid_t?
    ) -> [String: Set<pid_t>] {
        func bundle(of pid: pid_t) -> String? {
            path(pid).flatMap { executable in bundles.first { belongs(executable, to: $0) } }
        }
        var result: [String: Set<pid_t>] = [:]
        for pid in pids where pid > 0 {
            if let found = bundle(of: pid) ?? responsible(pid).flatMap({ $0 == pid ? nil : bundle(of: $0) }) {
                result[found, default: []].insert(pid)
            }
        }
        return result
    }

    /// Process IDs by the bundle they belong to.
    public static func processes(of bundles: Set<String>) -> [String: Set<pid_t>] {
        guard !bundles.isEmpty else { return [:] }
        var capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [:] }
        capacity += 32
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let count = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, capacity * Int32(MemoryLayout<pid_t>.stride)) }
        return grouped(Array(pids.prefix(Int(max(count, 0)))), into: bundles, path: path(of:), responsible: responsible(for:))
    }

    @discardableResult
    public static func set(_ confined: Bool, for pid: pid_t) -> Bool {
        // A process that has ended meanwhile leaves nothing to move.
        setpriority(PRIO_DARWIN_PROCESS, id_t(pid), confined ? PRIO_DARWIN_BG : 0) == 0 || errno == ESRCH
    }
}
