import Foundation

public protocol SensorSampling: Sendable {
    /// All usable sensors found so far. Vanished sensors simply stop appearing in readings.
    func descriptors() -> [SensorDescriptor]
    /// `full` reads every temperature. Otherwise only what a summary needs is read. Includes `SensorID.cpuHottest`, which
    /// is not in the list as long as the Mac has core sensors of its own.
    func sampleTemperatures(full: Bool) -> [SensorReading]
    func sampleElectrical() -> [SensorReading]
    /// Changes whenever `descriptors()` changes, so callers know to fetch the list again.
    var catalogRevision: Int { get }
}

public extension SensorSampling {
    var catalogRevision: Int { 0 }
}

/// Combines SMC and HID sensors, and filters garbage: this Mac really does report -9200 °C, NaN and fixed placeholder
/// values. Placeholders are rejected sample by sample, because they mean "powered down", not "broken".
///
/// Every sensor starts out waiting. It joins the list the first time it reports a real value, so a Mac that starts idle
/// does not lose its GPU sensors for the whole session, and a source that failed at first use is not lost either.
public final class SensorSampler: SensorSampling, @unchecked Sendable {
    /// How often waiting sensors are read again and new ones looked for. A dead key costs one read per interval.
    public static let dormantRecheck: TimeInterval = 10

    /// The SMC's own CPU maximum. `TCMz` includes the hotspot estimates, `TCMb` only the offset keys.
    static let maximumKeys: [SMCKey] = ["TCMz", "TCMb"]

    private struct SMCEntry {
        let key: SMCKey
        let id: SensorID
        let group: SensorGroup
        let isReading: Bool
    }

    private struct HIDEntry {
        let group: SensorGroup
        let name: String
    }

    private let smc: (any SMCReading)?
    private let hid: (any HIDSensorReading)?
    private let chip: ChipSensors
    private let clock: @Sendable () -> TimeInterval
    private let lock = NSLock()
    /// Only ever grows, so its length tells callers whether it changed.
    private var listed: [SensorDescriptor] = []
    private var smcActive: [SMCEntry] = []
    private var smcDormant: [SMCEntry] = []
    private var hidActive: [String: HIDEntry] = [:]
    private var hidDormant: [String: HIDEntry] = [:]
    private var electricalIDs: Set<SensorID> = []
    private var knowsSMCSensors = false
    private var hasMaximumKey = false
    private var hasStarted = false
    private var lastDormantCheck = -TimeInterval.infinity

    public init(
        smc: (any SMCReading)?, hid: (any HIDSensorReading)?, chip: ChipSensors = .current,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.smc = smc
        self.hid = hid
        self.chip = chip
        self.clock = clock
    }

    public var catalogRevision: Int {
        lock.withLock { listed.count }
    }

    public func descriptors() -> [SensorDescriptor] {
        lock.withLock {
            start()
            return listed
        }
    }

    public func sampleTemperatures(full: Bool) -> [SensorReading] {
        lock.withLock {
            start()
            return temperatures(full: full)
        }
    }

    public func sampleElectrical() -> [SensorReading] {
        lock.withLock {
            start()
            return electrical()
        }
    }

    /// `PSTR` is the only SMC power key listed as a sensor. It tracks system load only roughly: on adapter it read 9.8 to
    /// 19.3 W against telemetry's 10.3 to 23.2 W. So a Mac with a battery does not use it for the power figure.
    public static let systemPowerKey: SMCKey = "PSTR"

    private static func isSummaryGroup(_ group: SensorGroup) -> Bool {
        group.isCPU || group == .gpu || group == .ssd || group == .battery
    }

    /// The first list. What is awake now is on it before anyone asks for values.
    private func start() {
        guard !hasStarted else { return }
        _ = temperatures(full: true)
        _ = electrical()
        hasStarted = true
    }

    private func temperatures(full: Bool) -> [SensorReading] {
        let now = clock()
        let recheck = now - lastDormantCheck >= Self.dormantRecheck
        if recheck {
            lastDormantCheck = now
            if !knowsSMCSensors { findSMCSensors() }
        }

        var candidates: [SensorPlausibility.Candidate] = []
        candidates.reserveCapacity(smcActive.count)
        func read(_ entries: some Sequence<SMCEntry>) {
            for entry in entries {
                guard let value = smc?.number(entry.key) else { continue }
                candidates.append(.init(id: entry.id, group: entry.group, value: value, isReading: entry.isReading))
            }
        }
        let maximum = readMaximum()
        // Fast cores do not wait for the next recheck: an average without them would be too low until then. Where the SMC
        // has no maximum, they also have to show that they are asleep.
        let dormant = smcDormant.filter { recheck || ($0.group.isFastCPU && ($0.isReading || maximum == nil)) }
        if full || recheck {
            read((smcActive + dormant).filter { full || Self.isSummaryGroup($0.group) })
        } else {
            let wanted = smcActive.filter { Self.isSummaryGroup($0.group) } + dormant
            read(wanted.filter { $0.isReading || !$0.group.isCPU })
            // The offset and hotspot keys are already part of the maximum, unless it says no more than "40 °C or cooler".
            if maximum == nil || maximum == SensorPlausibility.diePlaceholder {
                let awake = Set(candidates.filter { SensorPlausibility.accepts($0.value, group: $0.group) }.map(\.group))
                read(wanted.filter { !$0.isReading && $0.group.isCPU && awake.contains($0.group) })
            }
        }
        readHID(full: full, recheck: recheck, into: &candidates)

        var accepted = SensorPlausibility.screen(candidates).accepted
        if !dormant.isEmpty || recheck { promote(Set(accepted.map(\.id))) }
        if let value = maximum ?? sleepingCores(candidates) { accepted.append(SensorReading(id: .cpuHottest, value: value, isReading: false)) }
        return accepted
    }

    private func readHID(full: Bool, recheck: Bool, into candidates: inout [SensorPlausibility.Candidate]) {
        guard let hid else { return }
        if recheck {
            for service in hid.services(kind: .temperature) where hidActive[service.identity] == nil && hidDormant[service.identity] == nil {
                hidDormant[service.identity] = HIDEntry(group: SensorCatalog.group(hidName: service.name), name: Self.displayName(service))
            }
        }
        let wanted = (recheck ? hidActive.merging(hidDormant) { first, _ in first } : hidActive).filter { full || Self.isSummaryGroup($0.value.group) }
        guard !wanted.isEmpty else { return }
        for reading in hid.read(kind: .temperature, identities: Set(wanted.keys)) {
            guard let entry = wanted[reading.service.identity] else { continue }
            candidates.append(.init(id: .hid(.temperature, identity: reading.service.identity), group: entry.group, value: reading.value))
        }
    }

    private func readMaximum() -> Double? {
        guard hasMaximumKey else { return nil }
        for key in Self.maximumKeys {
            if let value = smc?.number(key), SensorPlausibility.range(for: .cpu).contains(value) { return value }
        }
        return nil
    }

    /// Stands in for the maximum where the SMC has none: most of the known fast cores answer, and all they report is a
    /// placeholder. One dead key must not pass for a sleeping CPU, and one odd key must not hide that it sleeps.
    private func sleepingCores(_ candidates: [SensorPlausibility.Candidate]) -> Double? {
        let known = (smcActive + smcDormant).count { $0.group.isFastCPU && $0.isReading }
        let asleep = candidates.count { $0.group.isFastCPU && $0.isReading && SensorPlausibility.isAsleep($0.value) }
        return known > 0 && asleep * 2 >= known ? SensorPlausibility.diePlaceholder : nil
    }

    private func electrical() -> [SensorReading] {
        var result: [SensorReading] = []
        func add(_ id: SensorID, _ name: @autoclosure () -> String, _ kind: SensorKind, _ value: Double) {
            guard SensorCatalog.isPlausible(value, kind: kind) else { return }
            result.append(SensorReading(id: id, value: value))
            // Many read 0 until something draws current, so any of them can join late.
            guard electricalIDs.insert(id).inserted else { return }
            listed.append(SensorDescriptor(id: id, name: name(), group: .electrical, kind: kind))
        }
        if let value = smc?.number(Self.systemPowerKey) { add(.smc(Self.systemPowerKey), "System power PSTR", .power, value) }
        for (hidKind, kind) in [(HIDSensorKind.voltage, SensorKind.voltage), (.current, .current)] {
            for reading in hid?.read(kind: hidKind, identities: nil) ?? [] {
                add(.hid(kind, identity: reading.service.identity), Self.displayName(reading.service), kind, reading.value)
            }
        }
        return result
    }

    /// Moves waiting sensors that just reported a real value into the list.
    private func promote(_ accepted: Set<SensorID>) {
        for entry in smcDormant where accepted.contains(entry.id) {
            smcActive.append(entry)
            let name = SensorCatalog.smcName(key: entry.key.description, group: entry.group)
            listed.append(SensorDescriptor(id: entry.id, name: name, group: entry.group, kind: .temperature, isReading: entry.isReading))
        }
        smcDormant.removeAll { accepted.contains($0.id) }
        for (identity, entry) in hidDormant.sorted(by: { $0.key < $1.key }) {
            let id = SensorID.hid(.temperature, identity: identity)
            guard accepted.contains(id) else { continue }
            hidDormant[identity] = nil
            hidActive[identity] = entry
            listed.append(SensorDescriptor(id: id, name: entry.name, group: entry.group, kind: .temperature))
        }
    }

    /// Every temperature key that can be read. Tried again later when the SMC does not answer.
    private func findSMCSensors() {
        guard let smc, let count = try? smc.keyCount() else { return }
        var found = 0, unreadable = 0
        for index in 0..<count {
            guard let key = try? smc.key(at: index) else { continue }
            found += 1
            let name = key.description
            if chip.trustsMaximum, Self.maximumKeys.contains(key) { hasMaximumKey = true }
            guard SensorCatalog.isListedTemperatureKey(name, chip: chip) else { continue }
            guard let value = smc.number(key), value.isFinite else { unreadable += 1; continue }
            smcDormant.append(SMCEntry(
                key: key, id: .smc(key), group: SensorCatalog.group(smcKey: name, chip: chip), isReading: chip.keys[name]?.isReading ?? true
            ))
        }
        knowsSMCSensors = found > 0 && (unreadable == 0 || !smcDormant.isEmpty)
        // Nothing better on this Mac, so the maximum itself is the CPU sensor on the list.
        if hasMaximumKey, !smcDormant.contains(where: { $0.group.isCPU }), !listed.contains(where: { $0.id == .cpuHottest }) {
            listed.append(SensorDescriptor(id: .cpuHottest, name: "CPU, hottest", group: .cpu, kind: .temperature, isReading: false))
        }
    }

    private static func displayName(_ service: HIDServiceName) -> String {
        service.ordinal == 0 ? service.name : "\(service.name) (\(service.ordinal + 1))"
    }
}
