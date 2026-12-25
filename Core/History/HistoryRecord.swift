import Foundation

/// What is kept of one minute.
public struct HistoryMinute: Hashable, Sendable {
    /// Whole minutes since 1970.
    public var minute: Int
    public var hottest: Double?
    public var peak: Double?
    /// Share of the fan's range, 0 for standing still.
    public var fanShare: Double?
    public var fanRPM: Double?
    /// Everything the Mac drew, where it can be measured.
    public var watts: Double?
    public var battery: Double?
    public var onAdapter: Bool?
    public var level: HeatLevel
    public var apps: [HistoryApp]

    public init(
        minute: Int, hottest: Double? = nil, peak: Double? = nil, fanShare: Double? = nil, fanRPM: Double? = nil, watts: Double? = nil,
        battery: Double? = nil, onAdapter: Bool? = nil, level: HeatLevel = .calm, apps: [HistoryApp] = []
    ) {
        self.minute = minute
        self.hottest = hottest
        self.peak = peak
        self.fanShare = fanShare
        self.fanRPM = fanRPM
        self.watts = watts
        self.battery = battery
        self.onAdapter = onAdapter
        self.level = level
        self.apps = apps
    }
}

public struct HistoryApp: Hashable, Sendable, Identifiable {
    public let app: AppIdentity
    /// Average over the time asked about. Nil on Macs that do not count energy.
    public var watts: Double?
    public var cpu: Double
    public var id: String { app.id }

    public init(app: AppIdentity, watts: Double?, cpu: Double) {
        self.app = app
        self.watts = watts
        self.cpu = cpu
    }
}

public struct HistoryEvent: Hashable, Sendable {
    public enum Kind: Int, Sendable, CaseIterable {
        case started = 1
        case stopped
        case sleep
        case wake
        case adapterConnected
        case adapterDisconnected
        case scenarioStarted
        case scenarioEnded
        case fanMode
        case protection
    }

    public let time: Date
    public let kind: Kind
    /// A scenario's or fan mode's name. Never anything from another app's content.
    public let detail: String?

    public init(time: Date, kind: Kind, detail: String? = nil) {
        self.time = time
        self.kind = kind
        self.detail = detail
    }
}

/// One point on the chart: everything between `start` and `start + step`.
public struct HistoryPoint: Hashable, Sendable, Identifiable {
    public let start: Date
    /// Minutes with a record in this stretch. 0 never occurs: a stretch without records has no point.
    public let minutes: Int
    public let hottest: Double?
    public let lowest: Double?
    public let peak: Double?
    public let fanShare: Double?
    public let fanRPM: Double?
    public let watts: Double?
    public let battery: Double?
    public let level: HeatLevel
    /// The app that used the most in this stretch.
    public let main: HistoryApp?

    public var id: Date { start }
}

/// What one app used over a longer time.
public struct HistoryTotal: Hashable, Sendable, Identifiable {
    public let app: AppIdentity
    public let wattHours: Double?
    /// Hours of one full core.
    public let coreHours: Double
    public let minutes: Int
    public var id: String { app.id }
}

public enum HistorySpan: Int, CaseIterable, Codable, Sendable, Identifiable {
    case hour = 1
    case day = 24
    case week = 168
    case month = 720

    public var id: Int { rawValue }
    public var minutes: Int { rawValue * 60 }
    /// Minutes per point, so a chart never has more than about 360 of them.
    public var step: Int {
        switch self {
        case .hour: 1
        case .day: 5
        case .week: 30
        case .month: 120
        }
    }
}

/// Collects looks and turns every finished minute into one record.
public struct HistoryRecorder: Sendable {
    /// Apps kept per minute, and the least they must use to be worth a row.
    static let appsPerMinute = 5
    static let minimumWatts = 0.2
    static let minimumCores = 0.05

    private var minute: Int?
    private var temperatures: [Double] = []
    private var fans: [(share: Double, rpm: Double)] = []
    private var watts: [Double] = []
    private var level = HeatLevel.calm
    private var battery: Double?
    private var onAdapter: Bool?
    private var energy: [AppIdentity: Double] = [:]
    private var cpu: [AppIdentity: Double] = [:]
    private var usageSeconds = 0.0

    public init() {}

    /// Returns the previous minute once the first look of a later one arrives.
    public mutating func add(_ look: HeatLook, level: HeatLevel, battery: Double?, onAdapter: Bool?, at date: Date) -> HistoryMinute? {
        let now = Int(date.timeIntervalSince1970 / 60)
        let finished = minute != nil && minute != now ? flush() : nil
        minute = now
        if let value = look.hottest { temperatures.append(value) }
        if let share = look.fanShare, let rpm = look.fanRPM { fans.append((share, rpm)) }
        if let value = look.totalWatts { watts.append(value) }
        self.level = max(self.level, level)
        self.battery = battery ?? self.battery
        self.onAdapter = onAdapter ?? self.onAdapter
        if let usage = look.usage {
            usageSeconds += usage.seconds
            for app in usage.apps where app.cpu > 0 || app.watts ?? 0 > 0 {
                if let value = app.watts { energy[app.app, default: 0] += value * usage.seconds }
                cpu[app.app, default: 0] += app.cpu * usage.seconds
            }
        }
        return finished
    }

    /// Ends the current minute early, before sleep or quitting.
    public mutating func flush() -> HistoryMinute? {
        defer { self = HistoryRecorder() }
        guard let minute, !(temperatures.isEmpty && watts.isEmpty && cpu.isEmpty) else { return nil }
        func average(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
        let apps = usageSeconds > 0 ? cpu.map { app, value in
            HistoryApp(app: app, watts: energy.isEmpty ? nil : (energy[app] ?? 0) / usageSeconds, cpu: value / usageSeconds)
        } : []
        return HistoryMinute(
            minute: minute, hottest: average(temperatures), peak: temperatures.max(), fanShare: average(fans.map(\.share)),
            fanRPM: average(fans.map(\.rpm)), watts: average(watts), battery: battery, onAdapter: onAdapter, level: level,
            apps: Array(
                apps.filter { $0.watts.map { $0 >= Self.minimumWatts } ?? ($0.cpu >= Self.minimumCores) }
                    .sorted { ($0.watts ?? $0.cpu, $1.id) > ($1.watts ?? $1.cpu, $0.id) }.prefix(Self.appsPerMinute)
            )
        )
    }
}
