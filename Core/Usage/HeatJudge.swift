import Foundation

/// One look at everything that can explain a warm or loud Mac.
public struct HeatLook: Sendable {
    /// Seconds on a clock that only moves forward.
    public let time: TimeInterval
    public let hottest: Double?
    /// The fastest fan, as a share of its own range and in rpm. Nil on a Mac without fans.
    public let fanShare: Double?
    public let fanRPM: Double?
    public let usage: AppUsageSnapshot?
    /// Everything the Mac draws, where it can be measured.
    public let totalWatts: Double?
    public let chargingWatts: Double?
    /// macOS itself reports a serious or critical thermal state.
    public let isThrottling: Bool
    /// Fans run faster than macOS would let them because the owner, or a scenario, asked for it.
    public let fansAreForced: Bool

    public init(
        time: TimeInterval, hottest: Double?, fanShare: Double? = nil, fanRPM: Double? = nil, usage: AppUsageSnapshot? = nil,
        totalWatts: Double? = nil, chargingWatts: Double? = nil, isThrottling: Bool = false, fansAreForced: Bool = false
    ) {
        self.time = time
        self.hottest = hottest
        self.fanShare = fanShare
        self.fanRPM = fanRPM
        self.usage = usage
        self.totalWatts = totalWatts
        self.chargingWatts = chargingWatts
        self.isThrottling = isThrottling
        self.fansAreForced = fansAreForced
    }
}

public enum HeatLevel: Int, Codable, Comparable, Sendable {
    case calm
    case busy
    case warm
    case hot

    public static func < (a: HeatLevel, b: HeatLevel) -> Bool { a.rawValue < b.rawValue }
}

public enum HeatCause: Hashable, Sendable {
    /// Nothing to explain.
    case none
    /// Too little seen so far to name anything.
    case measuring
    case app(AppIdentity)
    case apps(AppIdentity, AppIdentity)
    case system(SystemTask)
    case systemProcess(String)
    case charging
    case fansByChoice
    /// Warm, and no single app stands out. An honest answer, not an error.
    case unclear
}

public struct HeatAnswer: Hashable, Sendable {
    public var level: HeatLevel
    public var cause: HeatCause
    /// What the cause uses: an app's watts, the power going into the battery, or everything when nothing stands out.
    public var watts: Double?
    /// CPU use of the cause where watts are unknown. 1 means one full core.
    public var cores: Double?
    /// How long the cause has been the same.
    public var duration: TimeInterval
    public var hottest: Double?
    public var fanRPM: Double?
    /// The program behind the app, such as "node" in Terminal.
    public var detail: String?

    public init(
        level: HeatLevel, cause: HeatCause, watts: Double? = nil, cores: Double? = nil, duration: TimeInterval = 0,
        hottest: Double? = nil, fanRPM: Double? = nil, detail: String? = nil
    ) {
        self.level = level
        self.cause = cause
        self.watts = watts
        self.cores = cores
        self.duration = duration
        self.hottest = hottest
        self.fanRPM = fanRPM
        self.detail = detail
    }
}

/// Decides how warm the Mac is and what is behind it. Works on averages, so one spike never changes the answer, and
/// names an app only when it clearly stands out.
public struct HeatJudge: Sendable {
    public struct Rules: Sendable {
        public var busy = 70.0
        public var warm = 85.0
        public var hot = 95.0
        /// This many busy cores are work worth naming, however cool the Mac stays.
        public var busyCores = 3.0
        /// A level ends this far below where it began.
        public var release = 5.0
        public var window: TimeInterval = 60
        public var temperatureWindow: TimeInterval = 30
        /// Below this much history nothing is named.
        public var minimum: TimeInterval = 8
        /// An app stands out with this many watts and this share of what all apps use together.
        public var watts = 4.0
        /// Saying who is busy blames nobody, so less is enough while the Mac is not warm.
        public var busyWatts = 1.5
        public var share = 0.4
        public var pairShare = 0.6
        /// The same, for Macs that do not count energy.
        public var cores = 1.0
        public var systemCores = 0.7
        public var charging = 30.0
        public var loudFans = 0.6

        public init() {}
    }

    public var rules = Rules()
    private var looks: [HeatLook] = []
    private var level = HeatLevel.calm
    private var standing: (ids: Set<String>, since: TimeInterval)?
    private var system: (loads: [SystemLoad], time: TimeInterval)?

    public init() {}

    /// True while a look at the processes of the system could settle the question. At most once a minute.
    public func wantsSystemLook(now: TimeInterval) -> Bool {
        guard level >= .warm, let last = looks.last, spanned >= rules.minimum else { return false }
        if let system, now - system.time < rules.window { return false }
        if case .unclear = cause(last).cause { return true }
        return false
    }

    public mutating func add(system loads: [SystemLoad], now: TimeInterval) {
        system = (loads, now)
    }

    public mutating func add(_ look: HeatLook) -> HeatAnswer {
        // After sleep or a long pause the past explains nothing.
        if let last = looks.last, look.time - last.time > rules.window * 2 || look.time < last.time {
            looks = []
            standing = nil
            system = nil
            level = .calm
        }
        looks.append(look)
        looks.removeAll { look.time - $0.time > rules.window }
        level = nextLevel(look)

        var answer = cause(look)
        answer.level = level
        answer.hottest = look.hottest
        answer.fanRPM = look.fanRPM
        answer.duration = trackDuration(of: answer.cause, now: look.time)
        return answer
    }

    /// Apps by what they used lately, largest first. Averaged, so a list built from it does not jump about.
    public func ranking(over seconds: TimeInterval = 20) -> [AppUsage] {
        averages(over: seconds).apps.map { AppUsage(app: $0.app, watts: $0.watts, cpu: $0.cores, gpuShare: $0.gpu, memory: $0.memory, busiest: $0.detail) }
    }

    // MARK: Level

    private var spanned: TimeInterval { (looks.last?.time ?? 0) - (looks.first?.time ?? 0) }

    private func averageTemperature(over seconds: TimeInterval, now: TimeInterval) -> Double? {
        let values = looks.filter { now - $0.time <= seconds }.compactMap(\.hottest)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func nextLevel(_ look: HeatLook) -> HeatLevel {
        let (apps, seconds) = averages(over: rules.window)
        let isWorking = seconds >= rules.minimum && apps.reduce(0) { $0 + $1.cores } >= rules.busyCores * (level > .calm ? 0.75 : 1)
        return max(temperatureLevel(look), isWorking ? .busy : .calm)
    }

    private func temperatureLevel(_ look: HeatLook) -> HeatLevel {
        guard let recent = averageTemperature(over: rules.temperatureWindow, now: look.time),
              let whole = averageTemperature(over: rules.window, now: look.time) else { return look.isThrottling ? .hot : .calm }
        func level(_ value: Double, minus margin: Double) -> HeatLevel {
            if value >= rules.hot - margin { return .hot }
            if value >= rules.warm - margin { return .warm }
            return value >= rules.busy - margin ? .busy : .calm
        }
        var rising = level(recent, minus: 0)
        // "Hot" needs to last. A few seconds at 95 °C are normal when a large job starts.
        if rising == .hot, spanned < rules.temperatureWindow * 0.8 { rising = .warm }
        if look.isThrottling { rising = .hot }
        if rising >= self.level { return rising }
        return max(rising, min(self.level, level(whole, minus: rules.release)))
    }

    // MARK: Cause

    private struct Average {
        let app: AppIdentity
        let watts: Double?
        let cores: Double
        let gpu: Double
        /// The latest figure. An average of memory says nothing.
        let memory: UInt64
        let detail: String?
    }

    /// Averages per app over the window, each look weighted by the time it covers.
    private func averages(over window: TimeInterval) -> (apps: [Average], seconds: TimeInterval) {
        let now = looks.last?.time ?? 0
        var energy: [AppIdentity: Double] = [:], cpu: [AppIdentity: Double] = [:], gpu: [AppIdentity: Double] = [:]
        var memory: [AppIdentity: UInt64] = [:], details: [AppIdentity: String] = [:]
        var seconds = 0.0, countsEnergy = false
        for usage in looks.filter({ now - $0.time < window }).compactMap(\.usage) {
            seconds += usage.seconds
            for app in usage.apps {
                if let watts = app.watts {
                    countsEnergy = true
                    energy[app.app, default: 0] += watts * usage.seconds
                }
                cpu[app.app, default: 0] += app.cpu * usage.seconds
                gpu[app.app, default: 0] += app.gpuShare * usage.seconds
                memory[app.app] = app.memory
                if let busiest = app.busiest { details[app.app] = busiest }
            }
        }
        guard seconds > 0 else { return ([], 0) }
        let apps = cpu.map { app, value in
            Average(
                app: app, watts: countsEnergy ? (energy[app] ?? 0) / seconds : nil, cores: value / seconds, gpu: (gpu[app] ?? 0) / seconds,
                memory: memory[app] ?? 0, detail: details[app]
            )
        }
        return (apps.sorted { ($0.watts ?? $0.cores, $1.app.id) > ($1.watts ?? $1.cores, $0.app.id) }, seconds)
    }

    private func cause(_ look: HeatLook) -> HeatAnswer {
        var answer = HeatAnswer(level: level, cause: .none)
        if look.fansAreForced, level < .warm, let share = look.fanShare, share >= rules.loudFans {
            answer.cause = .fansByChoice
            return answer
        }
        guard level > .calm else { return answer }
        let (apps, seconds) = averages(over: rules.window)
        guard seconds >= rules.minimum else {
            answer.cause = .measuring
            return answer
        }
        func weight(_ entry: Average) -> Double { entry.watts ?? entry.cores }
        let enough = level > .busy ? rules.watts : rules.busyWatts
        func isLarge(_ entry: Average) -> Bool { entry.watts.map { $0 >= enough } ?? (entry.cores >= rules.cores) }
        let total = apps.reduce(0) { $0 + weight($1) }
        let top = apps.first

        if let charging = look.chargingWatts, charging >= rules.charging, charging > (top?.watts ?? 0) * 2 {
            answer.cause = .charging
            answer.watts = charging
            return answer
        }
        if let top, isLarge(top), weight(top) >= total * rules.share {
            answer.cause = .app(top.app)
            if top.app.isSystem { answer.cause = SystemTask(process: top.app.name).map(HeatCause.system) ?? .systemProcess(top.app.name) }
            answer.watts = top.watts
            answer.cores = top.cores
            answer.detail = top.detail
            return answer
        }
        if apps.count > 1, isLarge(apps[1]), !apps[0].app.isSystem, !apps[1].app.isSystem, weight(apps[0]) + weight(apps[1]) >= total * rules.pairShare {
            answer.cause = .apps(apps[0].app, apps[1].app)
            answer.watts = apps[0].watts.map { $0 + (apps[1].watts ?? 0) }
            answer.cores = apps[0].cores + apps[1].cores
            return answer
        }
        if let system, look.time - system.time < rules.window * 1.5 {
            var tasks: [SystemTask: Double] = [:]
            for load in system.loads { SystemTask(process: load.name).map { tasks[$0, default: 0] += load.cpu } }
            if let busiest = tasks.max(by: { $0.value < $1.value }), busiest.value >= rules.systemCores {
                answer.cause = .system(busiest.key)
                answer.cores = busiest.value
                return answer
            }
        }
        answer.cause = .unclear
        answer.watts = look.totalWatts
        return answer
    }

    private mutating func trackDuration(of cause: HeatCause, now: TimeInterval) -> TimeInterval {
        let ids: Set<String>
        switch cause {
        case .none, .measuring, .unclear:
            standing = nil
            return 0
        case .app(let app): ids = [app.id]
        case .apps(let a, let b): ids = [a.id, b.id]
        case .system(let task): ids = ["task:" + task.rawValue]
        case .systemProcess(let name): ids = ["process:" + name]
        case .charging: ids = ["charging"]
        case .fansByChoice: ids = ["fans"]
        }
        // One app of a pair dropping out, or joining, does not start the clock again.
        if let standing, !standing.ids.isDisjoint(with: ids) {
            self.standing?.ids = ids
            return now - standing.since
        }
        // It has stood out for as long as the average needed to show it.
        let since = max(now - rules.window / 2, looks.first?.time ?? now)
        standing = (ids, since)
        return now - since
    }
}
