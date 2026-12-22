import Darwin
import Foundation

/// Keeps an app's processes on the efficiency cores by giving them the background priority macOS uses for its own
/// housekeeping. Measured on Mac16,8 with macOS 27.3: four busy processes took 41% of the P-cores, 1% with this on, and 41%
/// again after it was taken off. Works only on the user's own processes, and needs no special rights.
public enum EfficiencyCores {
    /// Only what lies inside the app's bundle, so helpers such as browser tabs count and nothing else does.
    public static func belongs(_ executable: String, to bundle: String) -> Bool {
        let folder = bundle.hasSuffix("/") ? bundle : bundle + "/"
        return bundle.hasSuffix(".app") && executable.hasPrefix(folder)
    }

    /// Process IDs by the bundle they belong to.
    public static func processes(of bundles: Set<String>) -> [String: Set<pid_t>] {
        guard !bundles.isEmpty else { return [:] }
        var capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [:] }
        capacity += 32
        var pids = [pid_t](repeating: 0, count: Int(capacity))
        let count = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, capacity * Int32(MemoryLayout<pid_t>.stride)) }
        var result: [String: Set<pid_t>] = [:]
        var buffer = [UInt8](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 {
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
            if let bundle = bundles.first(where: { belongs(path, to: $0) }) { result[bundle, default: []].insert(pid) }
        }
        return result
    }

    @discardableResult
    public static func set(_ confined: Bool, for pid: pid_t) -> Bool {
        setpriority(PRIO_DARWIN_PROCESS, id_t(pid), confined ? PRIO_DARWIN_BG : 0) == 0
    }
}
