import Foundation
import Shared

public enum SensorKind: String, Codable, Hashable, Sendable {
    case temperature
    case voltage
    case current
    case power

    public var range: ClosedRange<Double> {
        switch self {
        case .temperature: 1...130
        case .voltage: 0.01...60
        case .current: 0.0001...100
        case .power: 0...1000
        }
    }
}

public enum SensorGroup: String, CaseIterable, Codable, Hashable, Sendable {
    /// Cores of a type nobody has established.
    case cpu
    /// The fastest cores from M5 on.
    case cpuSuper
    case cpuPerformance
    case cpuEfficiency
    case gpu
    case soc
    case ssd
    case battery
    case enclosure
    case electrical
    case other

    /// True for the groups that make up "CPU" in summaries and fan control.
    public var isCPU: Bool { self == .cpu || isFastCPU || self == .cpuEfficiency }

    /// The cores that get hottest.
    var isFastCPU: Bool { self == .cpuSuper || self == .cpuPerformance }
}

/// Stable identity. HID names repeat, so HID sensors use name plus ordinal.
public struct SensorID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public static func smc(_ key: SMCKey) -> SensorID { SensorID(rawValue: "smc:\(key)") }

    public static func hid(_ kind: SensorKind, identity: String) -> SensorID {
        SensorID(rawValue: "hid:\(kind.rawValue):\(identity)")
    }

    /// The hottest spot over all CPU clusters, as the SMC works it out itself (`TCMz`, else `TCMb`).
    ///
    /// Clusters that sleep take part in it with their placeholder, so while one does, it never reads below exactly 40.0
    /// (compared with all core keys on Mac16,8). That value means "40 °C or cooler". It is not a temperature to show, but
    /// it does say that the CPU is being watched. The sampler also sends it, with that value, where the SMC has no such
    /// key and all the known fast cores are asleep.
    public static let cpuHottest = SensorID(rawValue: "cpu:hottest")

    public var description: String { rawValue }
}

public struct SensorDescriptor: Hashable, Sendable, Identifiable {
    public let id: SensorID
    public let name: String
    public let group: SensorGroup
    public let kind: SensorKind
    /// False for keys that hold a sensor's reading plus something. They count for the hottest value, not for averages.
    public let isReading: Bool

    public init(id: SensorID, name: String, group: SensorGroup, kind: SensorKind, isReading: Bool = true) {
        self.id = id
        self.name = name
        self.group = group
        self.kind = kind
        self.isReading = isReading
    }
}

public struct SensorReading: Hashable, Sendable {
    public let id: SensorID
    public let value: Double
    /// See `SensorDescriptor.isReading`.
    public let isReading: Bool

    public init(id: SensorID, value: Double, isReading: Bool = true) {
        self.id = id
        self.value = value
        self.isReading = isReading
    }
}

/// Classification of sensors by name. Apple publishes none of this. Core and GPU keys differ from chip to chip and come
/// from `ChipSensors`; the families below are the same on every Mac seen so far. The raw key stays visible in every name,
/// so users can check for themselves.
public enum SensorCatalog {
    public static func group(smcKey key: String, chip: ChipSensors) -> SensorGroup {
        if let known = chip.keys[key] { return known.group }
        if key.hasPrefix("Ts0") { return .soc }
        if key.hasPrefix("TB") { return .battery }
        if key.hasPrefix("Ta") || key == "TAOL" { return .enclosure }
        return .other
    }

    public static func group(hidName name: String) -> SensorGroup {
        if name.hasPrefix("NAND") { return .ssd }
        if name.hasPrefix("gas gauge") { return .battery }
        if name.hasPrefix("PMU tdie") { return .soc }
        // Older chips offer these: one name per cluster, "ACC", with a letter for its type that changed meaning with M5.
        if name.contains("ACC MTR Temp") { return .cpu }
        if name.hasPrefix("GPU MTR Temp") { return .gpu }
        return .other
    }

    /// Keys such as `Tpx0` repeat the hottest value of one cluster and would double count, so only the numbered families
    /// and a few individually checked keys are offered.
    public static func isListedTemperatureKey(_ key: String, chip: ChipSensors) -> Bool {
        guard key.hasPrefix("T"), key.count == 4 else { return false }
        return group(smcKey: key, chip: chip) != .other || key.hasPrefix("TH0") || key == "TW0P"
    }

    public static func smcName(key: String, group: SensorGroup) -> String {
        // Named so in the Linux files for the M5. On Mac16,8 it moved by 0.1 °C while the cores went from idle to full
        // load, but it was never compared with a thermometer.
        if key == "TAOL" { return "Ambient (estimate) TAOL" }
        let label: String
        switch group {
        case .cpu: label = "CPU"
        case .cpuSuper: label = "S-core cluster"
        case .cpuPerformance: label = "P-core cluster"
        case .cpuEfficiency: label = "E-core cluster"
        case .gpu: label = "GPU"
        case .soc: label = "SoC"
        case .battery: label = "Battery"
        case .enclosure: label = "Enclosure"
        default: label = "Sensor"
        }
        return "\(label) \(key)"
    }

    public static func isPlausible(_ value: Double, kind: SensorKind) -> Bool {
        value.isFinite && kind.range.contains(kind == .current ? abs(value) : value)
    }
}

/// Rejects temperatures that cannot be real, using what is known about where each sensor sits.
///
/// Observed on Mac16,8 with macOS 27.2 and 27.3 (`tools/probes/sensorglitch.swift`): while a cluster is powered down, its
/// die sensors report fixed placeholders instead of a temperature. The keys of a P cluster all read exactly 40.0 or 0.0, or
/// -4.0 with 1.5, 2.2 or 5.2 on the offset keys, which is -4.0 plus the offset. `Tg*` read -4.0, 0.0, 2.2 or 2.4, and `Ta0*`
/// sit at 0.0 or 8.3 for good. At idle this is most of the time. The old range check, 1 to 130 °C, let 1.5 to 8.3 °C and
/// 40.0 through, which showed up as a minimum of 5 °C and as a CPU stuck at exactly 40°.
public enum SensorPlausibility {
    /// Apple's lowest operating ambient temperature for its Macs is 10 °C, and a powered die or board cannot be colder
    /// than the air around it. A battery can be, for example straight after coming in from the cold.
    public static func range(for group: SensorGroup) -> ClosedRange<Double> {
        group == .battery ? 1...130 : 10...130
    }

    /// In one sample, a reading this far below the median of its own group is a placeholder, not a cold spot. Sensors on
    /// one die share its heat: under single-core load on Mac16,8 the P cluster spread was about 15 °C.
    public static let outlierMargin = 20.0
    /// The median means little in a smaller group.
    public static let minimumGroupForMedian = 4
    /// The placeholder core sensors report while powered down. A real die reading lands on exactly this value about
    /// once in a hundred samples at 40 °C, and losing that one sample costs nothing.
    public static let diePlaceholder = 40.0
    /// Real readings are fine-grained: in 30 s on Mac16,8 no more than 2 die sensors ever shared an exact value. This many
    /// identical values, making up this share of a group, are a placeholder whatever the value.
    public static let identicalCount = 4
    public static let identicalShare = 1.0 / 3.0

    /// Groups whose sensors sit on a die that can be powered down.
    public static func isDie(_ group: SensorGroup) -> Bool {
        group.isCPU || group == .gpu || group == .soc
    }

    public static func accepts(_ value: Double, group: SensorGroup) -> Bool {
        guard value.isFinite, range(for: group).contains(value) else { return false }
        return !(isDie(group) && value == diePlaceholder)
    }

    /// One of the values a powered-down die sensor reports, as opposed to an unreadable or broken one.
    static func isAsleep(_ value: Double) -> Bool {
        value == diePlaceholder || (-4..<range(for: .cpu).lowerBound).contains(value)
    }

    public struct Candidate: Sendable {
        public let id: SensorID
        public let group: SensorGroup
        public let value: Double
        public let isReading: Bool

        public init(id: SensorID, group: SensorGroup, value: Double, isReading: Bool = true) {
            self.id = id
            self.group = group
            self.value = value
            self.isReading = isReading
        }
    }

    /// Splits one sample into readings to keep and sensors that reported something impossible.
    public static func screen(_ candidates: [Candidate]) -> (accepted: [SensorReading], rejected: [Candidate]) {
        var inRange: [Candidate] = []
        var rejected: [Candidate] = []
        inRange.reserveCapacity(candidates.count)
        for candidate in candidates {
            if accepts(candidate.value, group: candidate.group) { inRange.append(candidate) } else { rejected.append(candidate) }
        }
        var byGroup: [SensorGroup: [Double]] = [:]
        for candidate in inRange { byGroup[candidate.group, default: []].append(candidate.value) }
        var medians: [SensorGroup: Double] = [:]
        var placeholders: [SensorGroup: Set<Double>] = [:]
        for (group, values) in byGroup {
            if isDie(group) {
                var counts: [Double: Int] = [:]
                for value in values { counts[value, default: 0] += 1 }
                let shared = counts.filter { $0.value >= identicalCount && Double($0.value) >= Double(values.count) * identicalShare }
                if !shared.isEmpty { placeholders[group] = Set(shared.keys) }
            }
            let real = values.filter { !(placeholders[group]?.contains($0) ?? false) }
            guard real.count >= minimumGroupForMedian else { continue }
            let sorted = real.sorted()
            let middle = sorted.count / 2
            medians[group] = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        }
        // The offset alone can pass for a temperature: with its E cluster asleep an M1 Pro shows 0.0 and 13.4. So the
        // other keys of a site count only while a reading of the same group does.
        let awake = Set(inRange.filter { $0.isReading && placeholders[$0.group]?.contains($0.value) != true }.map(\.group))
        var accepted: [SensorReading] = []
        accepted.reserveCapacity(inRange.count)
        for candidate in inRange {
            if placeholders[candidate.group]?.contains(candidate.value) == true || !awake.contains(candidate.group) {
                rejected.append(candidate)
            } else if let median = medians[candidate.group], candidate.value < median - outlierMargin {
                rejected.append(candidate)
            } else {
                accepted.append(SensorReading(id: candidate.id, value: candidate.value, isReading: candidate.isReading))
            }
        }
        return (accepted, rejected)
    }
}

/// Temperature figures the rest of the app cares about, derived from one set of readings.
public struct TemperatureSummary: Hashable, Sendable {
    /// Nil while nothing is known beyond "40 °C or cooler", or when this Mac publishes no CPU temperature.
    public let cpuHottest: Double?
    public let cpuAverage: Double?
    /// Nil while every performance core is powered down.
    public let performanceAverage: Double?
    public let gpu: Double?
    public let ssd: Double?
    public let battery: Double?
    /// True when `cpuHottest` really speaks for the cores that get hottest, not only for the efficiency cores or the GPU.
    /// Cores that are powered down count as watched. The helper controls fans only while this holds.
    public let coversCPU: Bool

    public init(cpuHottest: Double?, cpuAverage: Double?, performanceAverage: Double? = nil, gpu: Double?, ssd: Double?, battery: Double?, coversCPU: Bool? = nil) {
        self.cpuHottest = cpuHottest
        self.cpuAverage = cpuAverage
        self.performanceAverage = performanceAverage
        self.gpu = gpu
        self.ssd = ssd
        self.battery = battery
        self.coversCPU = coversCPU ?? (cpuHottest != nil)
    }

    /// `coversCPU` rests on two things only: the SMC's own maximum, `SensorID.cpuHottest`, or a live sensor in a group
    /// that `ChipSensors` hands out for load-tested performance or super cores.
    public static func make(readings: [SensorReading], groupOf: (SensorID) -> SensorGroup?) -> TemperatureSummary {
        var cpuSum = 0.0, cpuCount = 0.0
        var performanceSum = 0.0, performanceCount = 0.0
        var cpuMax: Double?, gpuMax: Double?, ssdMax: Double?, batteryMax: Double?
        var covers = false
        for reading in readings {
            if reading.id == .cpuHottest {
                covers = true
                if reading.value != SensorPlausibility.diePlaceholder { cpuMax = Swift.max(cpuMax ?? reading.value, reading.value) }
                continue
            }
            let group = groupOf(reading.id)
            switch group {
            case .cpu, .cpuSuper, .cpuPerformance, .cpuEfficiency:
                cpuMax = Swift.max(cpuMax ?? reading.value, reading.value)
                if group?.isFastCPU == true { covers = true }
                guard reading.isReading else { continue }
                if group == .cpuPerformance {
                    performanceSum += reading.value
                    performanceCount += 1
                }
                cpuSum += reading.value
                cpuCount += 1
            case .gpu:
                gpuMax = Swift.max(gpuMax ?? reading.value, reading.value)
            case .ssd:
                ssdMax = Swift.max(ssdMax ?? reading.value, reading.value)
            case .battery:
                batteryMax = Swift.max(batteryMax ?? reading.value, reading.value)
            default:
                break
            }
        }
        return TemperatureSummary(
            cpuHottest: cpuMax,
            cpuAverage: cpuCount > 0 ? cpuSum / cpuCount : nil,
            performanceAverage: performanceCount > 0 ? performanceSum / performanceCount : nil,
            gpu: gpuMax,
            ssd: ssdMax,
            battery: batteryMax,
            coversCPU: covers
        )
    }

    /// What a fan curve that follows this sensor goes by. A custom sensor is not part of a summary, so the hottest stands in.
    public func value(for sensor: ControlSensor) -> Double? {
        switch sensor {
        case .cpuAverage: cpuAverage ?? cpuBound
        // Idle performance cores power down and stop reporting. That means cool, not a lost sensor.
        case .performanceAverage: performanceAverage ?? cpuAverage ?? cpuBound
        case .cpuHottest: cpuBound
        case .gpu: gpu
        case .ssd: ssd
        case .battery: battery
        case .hottest, .custom: hottest ?? cpuBound
        }
    }

    /// The hottest CPU value, or the most it can be while the SMC says no more than "40 °C or cooler". Without this, a
    /// curve on a cool Mac would look as if it had lost its sensor. It never understates, so it also stands in for an
    /// average where a chip's single sensors are not known.
    private var cpuBound: Double? {
        cpuHottest ?? (coversCPU ? SensorPlausibility.diePlaceholder : nil)
    }

    /// Hottest of everything known, for the status line and the Temperature module.
    public var hottest: Double? {
        [cpuHottest, gpu, ssd, battery].compactMap { $0 }.max()
    }
}
