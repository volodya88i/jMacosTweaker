import Foundation
import Shared

/// Settings that hold while something is true: an app is open, the Mac runs from its battery, it is evening.
/// A scenario lies over the owner's own settings and never changes them, so when it ends there is nothing to put back.
/// Energy modes are the exception, because macOS stores those itself; see `EnergyPlan`.
public struct Scenario: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var isOn = true
    public var when = ScenarioConditions()
    public var then = ScenarioActions()

    public init(name: String) {
        self.name = name
    }

    /// Something to wait for and something to do. Without the first it would always be on, without the second do nothing.
    public var isComplete: Bool { !when.isEmpty && !then.isEmpty }
}

public struct ScenarioApp: Codable, Hashable, Identifiable, Sendable {
    /// The bundle identifier, so an app that is updated or moved is still found.
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Every condition that is set has to hold. Of several apps, one is enough.
public struct ScenarioConditions: Codable, Hashable, Sendable {
    public var apps: [ScenarioApp] = []
    /// The app has to be the one in use, not just open.
    public var inFront = false
    public var power: PowerSource?
    public var hours: ScenarioHours?
    /// True asks for an external display, false for none.
    public var externalDisplay: Bool?

    public init() {}

    public var isEmpty: Bool { apps.isEmpty && power == nil && hours == nil && externalDisplay == nil }

    public func hold(in state: ScenarioState) -> Bool {
        guard !isEmpty else { return false }
        if !apps.isEmpty {
            let ids = apps.map(\.id)
            guard inFront ? state.frontApp.map(ids.contains) ?? false : !state.openApps.isDisjoint(with: ids) else { return false }
        }
        if let power, power != state.power { return false }
        if let externalDisplay, externalDisplay != state.hasExternalDisplay { return false }
        if let hours, !hours.contains(state.date, calendar: state.calendar) { return false }
        return true
    }
}

/// A part of the day. An end at or before the start is on the next day, which belongs to the day it began on.
public struct ScenarioHours: Codable, Hashable, Sendable {
    /// Minutes after midnight.
    public var start: Int
    public var end: Int
    /// As in `Calendar`: 1 is Sunday.
    public var days: Set<Int>

    public static let everyDay = Set(1...7)

    public init(start: Int, end: Int, days: Set<Int> = everyDay) {
        self.start = start
        self.end = end
        self.days = days
    }

    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        let parts = calendar.dateComponents([.hour, .minute, .weekday], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let today = parts.weekday ?? 1
        if start < end { return days.contains(today) && (start..<end).contains(minute) }
        let yesterday = today == 1 ? 7 : today - 1
        return (minute >= start && days.contains(today)) || (minute < end && days.contains(yesterday))
    }

    /// The next time `contains` can change, so nothing has to look at the clock in between.
    public func nextChange(after date: Date, calendar: Calendar) -> Date? {
        [start, end].compactMap {
            calendar.nextDate(after: date, matching: DateComponents(hour: $0 / 60, minute: $0 % 60, second: 0), matchingPolicy: .nextTime)
        }.min()
    }

    var clamped: ScenarioHours {
        ScenarioHours(start: min(max(start, 0), 1439), end: min(max(end, 0), 1439), days: days.intersection(Self.everyDay))
    }
}

public enum ScenarioFan: Codable, Hashable, Sendable {
    case auto, maximum
    case fixed(percent: Double)
    /// One of the owner's saved curves, by name.
    case curve(name: String)
}

public enum ScenarioAwake: String, Codable, Hashable, Sendable {
    case system, display
}

public struct ScenarioActions: Codable, Hashable, Sendable {
    public var fan: ScenarioFan?
    public var awake: ScenarioAwake?
    public var energy: EnergyMode?

    public init() {}

    public var isEmpty: Bool { fan == nil && awake == nil && energy == nil }
}

/// What the conditions are compared with.
public struct ScenarioState: Sendable {
    public var openApps: Set<String>
    public var frontApp: String?
    public var power: PowerSource
    public var hasExternalDisplay: Bool
    public var date: Date
    public var calendar: Calendar

    public init(openApps: Set<String> = [], frontApp: String? = nil, power: PowerSource = .adapter, hasExternalDisplay: Bool = false,
                date: Date = Date(), calendar: Calendar = .current) {
        self.openApps = openApps
        self.frontApp = frontApp
        self.power = power
        self.hasExternalDisplay = hasExternalDisplay
        self.date = date
        self.calendar = calendar
    }
}

public enum ScenarioSetting: Hashable, Sendable {
    case fans, awake, energy
}

/// What all active scenarios ask for together.
public struct ScenarioOutcome: Hashable, Sendable {
    public struct Choice<Value: Hashable & Sendable>: Hashable, Sendable {
        public var value: Value
        public var scenario: UUID
    }

    public var fan: Choice<ScenarioFan>?
    public var awake: Choice<ScenarioAwake>?
    public var energy: Choice<EnergyMode>?

    public init() {}

    /// The first active scenario in the list decides, separately for each setting. One the owner changed by hand is left
    /// alone until the scenario that had decided it ends, or one further up starts.
    public init(active: [Scenario], takenOver: [ScenarioSetting: UUID]) {
        func first<Value>(_ setting: ScenarioSetting, _ value: (ScenarioActions) -> Value?) -> Choice<Value>? {
            for scenario in active {
                guard let wanted = value(scenario.then) else { continue }
                return takenOver[setting] == scenario.id ? nil : Choice(value: wanted, scenario: scenario.id)
            }
            return nil
        }
        fan = first(.fans, \.fan)
        awake = first(.awake, \.awake)
        energy = first(.energy, \.energy)
    }
}

public enum ScenarioRules {
    public static func active(_ scenarios: [Scenario], in state: ScenarioState) -> [Scenario] {
        scenarios.filter { $0.isOn && $0.isComplete && $0.when.hold(in: state) }
    }

    /// Seconds a change has to last. Ending waits longer, so a glance at another app or a loose cable does not make fans
    /// and energy modes go back and forth.
    public static func delay(from old: [UUID], to new: [UUID]) -> TimeInterval {
        Set(new).isSubset(of: old) ? 10 : 2
    }

    /// Settings files come from anywhere: every number back in range, every identifier once.
    public static func normalized(_ scenarios: [Scenario]) -> [Scenario] {
        var seen = Set<UUID>()
        return scenarios.filter { seen.insert($0.id).inserted }.map { scenario in
            var result = scenario
            result.when.hours = scenario.when.hours?.clamped
            if case let .fixed(percent) = scenario.then.fan {
                result.then.fan = .fixed(percent: percent.isFinite ? min(max(percent, 0), 100) : 0)
            }
            return result
        }
    }
}

/// Decodes to nil instead of failing, so one entry from a newer version does not lose the whole list.
public struct Lenient<Value: Decodable>: Decodable {
    public let value: Value?

    public init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// What was set before a scenario changed the energy mode. Kept on disk, so it can be put back after a crash too.
public struct EnergyRecord: Codable, Hashable, Sendable {
    public var applied: EnergyMode
    public var originals: [PowerSource: EnergyMode]
    /// Where the mode has arrived: the helper said so, or it was there already. The rest is asked for again. A mode that
    /// differs after that was changed by the owner, and stays.
    public var confirmed: Set<PowerSource>

    /// Without `confirmed`, everything has arrived.
    public init(applied: EnergyMode, originals: [PowerSource: EnergyMode], confirmed: Set<PowerSource>? = nil) {
        self.applied = applied
        self.originals = originals
        self.confirmed = confirmed ?? Set(originals.keys)
    }

    /// Records from version 0.3.4 and earlier do not say what has arrived.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            applied: container.decode(EnergyMode.self, forKey: .applied),
            originals: container.decode([PowerSource: EnergyMode].self, forKey: .originals),
            confirmed: container.decodeIfPresent(Set<PowerSource>.self, forKey: .confirmed)
        )
    }

    public var isConfirmed: Bool { confirmed.isSuperset(of: originals.keys) }
}

/// The steps from the energy modes set now to the ones wanted, and what to remember for the way back.
public struct EnergyPlan: Hashable, Sendable {
    public var requests: [EnergyRequest] = []
    /// To be written before the requests are sent. Each one that succeeds is then added to `confirmed`.
    public var record: EnergyRecord?

    public init(wanted: EnergyMode?, record: EnergyRecord?, current: [PowerSource: EnergyMode]) {
        var originals: [PowerSource: EnergyMode] = [:]
        var confirmed: Set<PowerSource> = []
        for source in PowerSource.allCases {
            // Already done. A mode that differs now was changed by the owner in System Settings, and stays.
            if let record, record.applied == wanted, record.confirmed.contains(source) {
                originals[source] = record.originals[source]
                confirmed.insert(source)
                continue
            }
            guard let now = current[source] else { continue }
            // Only a mode still as the scenario left it goes back to the original.
            let own = record.flatMap { now == $0.applied ? $0.originals[source] : nil } ?? now
            originals[source] = own
            let target = wanted ?? own
            if target == now {
                confirmed.insert(source)
            } else {
                requests.append(EnergyRequest(source: source, mode: target))
            }
        }
        self.record = wanted.map { EnergyRecord(applied: $0, originals: originals, confirmed: confirmed) }
    }
}
