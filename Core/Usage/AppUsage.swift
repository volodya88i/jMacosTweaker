import Foundation

/// Who a process belongs to: the app the owner knows, or the tool itself when no app stands behind it.
public struct AppIdentity: Hashable, Codable, Sendable, Identifiable {
    /// Path of the app bundle, or the name of a tool or system process. Doubles as the key in the history.
    public let id: String
    public let name: String
    /// Part of macOS and not something one opens, such as Spotlight's indexer.
    public let isSystem: Bool

    public init(id: String, name: String, isSystem: Bool = false) {
        self.id = id
        self.name = name
        self.isSystem = isSystem
    }

    public var isApp: Bool { id.hasSuffix(".app") }
}

/// What one app used between two looks, all of its processes together.
public struct AppUsage: Hashable, Sendable, Identifiable {
    public let app: AppIdentity
    /// CPU energy from the kernel's counter plus the app's share of the GPU's power. Nil where the kernel counts none.
    public let watts: Double?
    /// 1 means one full core.
    public let cpu: Double
    /// Share of all GPU work in the interval, 0 to 1.
    public let gpuShare: Double
    public let memory: UInt64
    /// The process that used the most, when it is a program of its own started from the app: "node" inside Terminal.
    public let busiest: String?

    public var id: String { app.id }

    public init(app: AppIdentity, watts: Double?, cpu: Double, gpuShare: Double = 0, memory: UInt64 = 0, busiest: String? = nil) {
        self.app = app
        self.watts = watts
        self.cpu = cpu
        self.gpuShare = gpuShare
        self.memory = memory
        self.busiest = busiest
    }
}

public struct AppUsageSnapshot: Hashable, Sendable {
    /// Largest first: by watts where they are known, otherwise by CPU.
    public let apps: [AppUsage]
    /// Who holds the most memory, busy or not, largest first.
    public let largest: [AppUsage]
    public let gpuWatts: Double?
    public let seconds: TimeInterval

    public init(apps: [AppUsage], largest: [AppUsage] = [], gpuWatts: Double? = nil, seconds: TimeInterval) {
        self.largest = largest
        self.apps = apps.sorted { ($0.watts ?? $0.cpu, $0.cpu, $1.app.name) > ($1.watts ?? $1.cpu, $1.cpu, $0.app.name) }
        self.gpuWatts = gpuWatts
        self.seconds = seconds
    }
}

public protocol AppUsageReading: Sendable {
    /// Nil on the first call, because every figure is a difference.
    func sample() -> AppUsageSnapshot?
}

/// Pure rules for sorting processes into apps, testable without processes.
public enum AppGrouping {
    /// The outermost bundle, so helpers nested inside an app count for the app: Chrome's renderers live in
    /// `Google Chrome.app/…/Google Chrome Helper.app`.
    public static func bundle(in path: String) -> String? {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" }
    }

    /// `responsible` is the path of the process macOS holds responsible, which is how Safari's web pages, run from
    /// WebKit's framework, and commands started in Terminal find their app.
    public static func identity(path: String, responsible: String?) -> AppIdentity {
        if let bundle = bundle(in: path) ?? responsible.flatMap(bundle) {
            return AppIdentity(id: bundle, name: String(fileName(bundle).dropLast(4)), isSystem: isSystemAgent(bundle))
        }
        return AppIdentity(id: fileName(path), name: fileName(path), isSystem: isSystemPath(path))
    }

    public static func fileName(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// A program the app started but does not contain. An app's own helpers and macOS services working for it say nothing
    /// the app's name does not.
    public static func isGuest(path: String, of app: AppIdentity) -> Bool {
        app.isApp && !path.hasPrefix(app.id + "/") && !isSystemPath(path)
    }

    static func isSystemPath(_ path: String) -> Bool {
        ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
    }

    /// Apple keeps the apps people open in /System/Applications. Of the rest only the Finder is one.
    static func isSystemAgent(_ bundle: String) -> Bool {
        isSystemPath(bundle) && !bundle.hasPrefix("/System/Applications/") && !bundle.hasPrefix("/System/Cryptexes/App/") && fileName(bundle) != "Finder.app"
    }
}

/// Counters of one process. All of them only grow while it lives.
public struct ProcessCounters: Hashable, Sendable {
    public var started: UInt64
    public var parent: Int32
    /// CPU time in seconds, its own and that of children that ended and were waited for.
    public var cpu: Double
    public var childCPU: Double
    /// Joules spent on the CPU. The kernel leaves GPU work out: a 22 W GPU load showed up as 0.009 W on Mac16,8.
    public var energy: Double
    public var memory: UInt64

    public init(started: UInt64 = 0, parent: Int32 = 0, cpu: Double, childCPU: Double = 0, energy: Double = 0, memory: UInt64 = 0) {
        self.started = started
        self.parent = parent
        self.cpu = cpu
        self.childCPU = childCPU
        self.energy = energy
        self.memory = memory
    }
}

/// Turns two looks at every process into one figure per app.
public enum UsageMath {
    struct Sum {
        var energy = 0.0
        var cpu = 0.0
        var uncounted = 0.0
        var gpu = 0.0
        var memory: UInt64 = 0
    }

    /// `gpuTimes` are differences already, in any unit. `guest` names a process that says more than its app, and is
    /// asked only for the busiest one of each app.
    public static func apps(
        old: [Int32: ProcessCounters], new: [Int32: ProcessCounters], gpuTimes: [Int32: Double], gpuWatts: Double?, seconds: TimeInterval,
        identity: (Int32) -> AppIdentity?, guest: (Int32) -> String?
    ) -> AppUsageSnapshot {
        guard seconds > 0 else { return AppUsageSnapshot(apps: [], gpuWatts: gpuWatts, seconds: 0) }
        var ended: [Int32: Double] = [:]
        for (pid, counters) in old where new[pid]?.started != counters.started {
            // If the parent ended too, the time went on to the parent's parent. A few steps are enough for any build.
            var heir = counters.parent
            for _ in 0..<16 {
                guard let parent = old[heir], new[heir]?.started != parent.started else { break }
                heir = parent.parent
            }
            ended[heir, default: 0] += counters.cpu + counters.childCPU
        }
        var sums: [AppIdentity: Sum] = [:]
        var allEnergy = 0.0, allCPU = 0.0
        var busiest: [AppIdentity: (pid: Int32, energy: Double)] = [:]
        for (pid, now) in new {
            guard let app = identity(pid) else { continue }
            var sum = sums[app] ?? Sum()
            defer { sums[app] = sum }
            sum.memory += now.memory
            // A process that started since the last look spent all it has in this interval.
            let before = old[pid].flatMap { $0.started == now.started ? $0 : nil } ?? ProcessCounters(cpu: 0)
            let isNew = old[pid]?.started != now.started
            let cpu = max(now.cpu - before.cpu, 0), energy = max(now.energy - before.energy, 0)
            sum.cpu += cpu
            sum.energy += energy
            allCPU += cpu
            allEnergy += energy
            // Compilers and scripts live for less than one interval. Their time reaches the parent when they end. What
            // was already counted while they ran is taken off again.
            if !isNew { sum.uncounted += max(now.childCPU - before.childCPU - (ended[pid] ?? 0), 0) }
            if energy + cpu > busiest[app]?.energy ?? 0 { busiest[app] = (pid, energy + cpu) }
        }
        let gpuTotal = gpuTimes.values.reduce(0) { $0 + max($1, 0) }
        if gpuTotal > 0 {
            for (pid, time) in gpuTimes where time > 0 {
                guard let app = identity(pid) else { continue }
                sums[app, default: Sum()].gpu += time / gpuTotal
            }
        }
        // Energy of ended children is not reported, only their time. It is priced like the app's other work.
        let average = allCPU > 0 ? allEnergy / allCPU : 0
        let countsEnergy = allEnergy > 0
        // Of about 400 programs on a Mac some 30 do anything in ten seconds. The rest only make every average slower.
        func usage(_ app: AppIdentity, _ sum: Sum) -> AppUsage {
            let cpu = (sum.cpu + sum.uncounted) / seconds
            let price = sum.cpu > 0.05 ? sum.energy / sum.cpu : average
            let watts = (sum.energy + sum.uncounted * price) / seconds + sum.gpu * (gpuWatts ?? 0)
            return AppUsage(app: app, watts: countsEnergy ? watts : nil, cpu: cpu, gpuShare: sum.gpu, memory: sum.memory, busiest: busiest[app].flatMap { guest($0.pid) })
        }
        let apps = sums.map { usage($0, $1) }.filter { $0.cpu > 0.001 || $0.gpuShare > 0.001 || ($0.watts ?? 0) > 0.005 }
        let largest = sums.sorted { ($0.value.memory, $1.key.id) > ($1.value.memory, $0.key.id) }.prefix(12).map { usage($0.key, $0.value) }
        return AppUsageSnapshot(apps: apps, largest: largest, gpuWatts: gpuWatts, seconds: seconds)
    }
}
