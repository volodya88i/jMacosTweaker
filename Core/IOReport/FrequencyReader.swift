import Foundation
import IOKit

public protocol FrequencyReading: Sendable {
    func sample() -> FrequencySnapshot?
}

/// Pure frequency math, testable without IOReport.
public enum FrequencyMath {
    /// `pmgr` tables have three formats, far enough apart to tell by size. Plain CPU tables store a period where MHz =
    /// 65536000 / value (M4 Pro: 14524 -> 4512, 25283 -> 2592). GPU tables, and the `-sram` CPU tables up to M3, store
    /// hertz (1578000000). From M4 on the `-sram` CPU tables store kilohertz (4512000). Out-of-range entries become nil.
    public static func decodeTable(_ data: Data) -> [Double?] {
        stride(from: 0, to: data.count - data.count % 8, by: 8).map { offset in
            let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(data[data.startIndex + offset + $1]) << UInt32($1 * 8) }
            guard raw > 0 else { return nil }
            let mhz = raw >= 100_000_000 ? Double(raw) / 1_000_000 : raw >= 300_000 ? Double(raw) / 1000 : 65_536_000 / Double(raw)
            return (50...8000).contains(mhz) ? mhz : nil
        }
    }

    /// Residency-weighted average over active states. Returns nil if no active residency exists, or the table does
    /// not match the state count, because then the mapping cannot be trusted.
    public static func average(residencies: [Int64], table: [Double?]) -> Double? {
        guard residencies.count == table.count else { return nil }
        var weighted = 0.0, total = 0.0
        for (residency, mhz) in zip(residencies, table) where residency > 0 {
            guard let mhz else { continue }
            weighted += Double(residency) * mhz
            total += Double(residency)
        }
        return total > 0 ? weighted / total : nil
    }
}

/// The frequency tables of one Mac, and which one belongs to which cores.
struct FrequencyTables {
    static let gpu = 9
    /// The tables of the slowest and the fastest cores from M1 to M4, and on M6.
    static let slowest = 1, fastest = 5

    private let plain: [Int: [Double?]]
    private let sram: [Int: [Double?]]
    /// Table numbers from the slowest to the fastest cluster, where the chip says so itself (`acc-clusters`).
    private let ranked: [Int]

    /// - Parameter properties: `voltage-states<n>`, `voltage-states<n>-sram` and `acc-clusters`, as the registry has them.
    init(_ properties: [String: Data]) {
        var plain: [Int: [Double?]] = [:], sram: [Int: [Double?]] = [:]
        for (name, data) in properties where name.hasPrefix("voltage-states") {
            let table = FrequencyMath.decodeTable(data)
            // Some Macs publish plain tables that hold only zeros.
            guard table.contains(where: { $0 != nil }) else { continue }
            let suffix = name.dropFirst("voltage-states".count)
            if let number = Int(suffix) { plain[number] = table }
            if suffix.hasSuffix("-sram"), let number = Int(suffix.dropLast(5)) { sram[number] = table }
        }
        self.plain = plain
        self.sram = sram
        // Eight bytes per cluster: the table's number, then a rank that grows with speed.
        let clusters = [UInt8](properties["acc-clusters"] ?? Data())
        let pairs = stride(from: 0, to: clusters.count - clusters.count % 8, by: 8).map { (table: Int(clusters[$0]), rank: clusters[$0 + 1]) }
        ranked = Dictionary(pairs.map { ($0.rank, $0.table) }, uniquingKeysWith: { first, _ in first }).sorted { $0.key < $1.key }.map(\.value)
    }

    func gpu(states: Int) -> [Double?]? { table(Self.gpu, states: states) }

    /// The table for the cores with this letter, or nil if none fits. The number of states has to match, because the
    /// residencies are assigned by position.
    func cores(_ letter: Character, of present: Set<Character>, states: Int) -> [Double?]? {
        let order = CPUTopology.letters.reversed().filter(present.contains)
        if ranked.count == order.count, let position = order.firstIndex(of: letter), let match = table(ranked[position], states: states) { return match }
        if let match = table(letter == "E" ? Self.slowest : Self.fastest, states: states) { return match }
        // Any other table with as many states will do as long as there is only one answer.
        let others = Set(plain.keys).union(sram.keys).subtracting([Self.gpu]).compactMap { table($0, states: states) }
        return Set(others).count == 1 ? others.first : nil
    }

    private func table(_ number: Int, states: Int) -> [Double?]? {
        [plain[number], sram[number]].compactMap { $0 }.first { $0.count == states }
    }
}

/// Average CPU and GPU frequency from IOReport. The subscription is created on first use and kept, but nothing is read unless a view asks for frequency. A core type or GPU whose
/// table cannot be found has no figure.
public final class FrequencyReader: FrequencyReading, @unchecked Sendable {
    private typealias CopyGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFDictionary>?
    private typealias CreateSubscription = @convention(c) (
        UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?, UInt64, CFTypeRef?
    ) -> OpaquePointer?
    private typealias Samples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Text = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StateCount = @convention(c) (CFDictionary) -> Int32
    private typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias Residency = @convention(c) (CFDictionary, Int32) -> Int64

    private let copyGroup: CopyGroup
    private let createSubscription: CreateSubscription
    private let samples: Samples
    private let delta: Delta
    private let channelName: Text
    private let stateCount: StateCount
    private let stateName: StateName
    private let residency: Residency

    private let lock = NSLock()
    private var subscription: OpaquePointer?
    private var subscribed: CFMutableDictionary?
    private var previous: CFDictionary?
    private var tables: FrequencyTables?
    private let clusterKinds = CPUTopology.clusterKinds()

    public init?() {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let copyGroup = symbol("IOReportCopyChannelsInGroup", as: CopyGroup.self),
              let createSubscription = symbol("IOReportCreateSubscription", as: CreateSubscription.self),
              let samples = symbol("IOReportCreateSamples", as: Samples.self),
              let delta = symbol("IOReportCreateSamplesDelta", as: Delta.self),
              let channelName = symbol("IOReportChannelGetChannelName", as: Text.self),
              let stateCount = symbol("IOReportStateGetCount", as: StateCount.self),
              let stateName = symbol("IOReportStateGetNameForIndex", as: StateName.self),
              let residency = symbol("IOReportStateGetResidency", as: Residency.self) else { return nil }
        self.copyGroup = copyGroup
        self.createSubscription = createSubscription
        self.samples = samples
        self.delta = delta
        self.channelName = channelName
        self.stateCount = stateCount
        self.stateName = stateName
        self.residency = residency
    }

    public func sample() -> FrequencySnapshot? {
        lock.withLock {
            guard ensureSubscribed(), let subscription, let subscribed,
                  let current = samples(subscription, subscribed, nil)?.takeRetainedValue() else { return nil }
            defer { previous = current }
            guard let previous,
                  let difference = delta(previous, current, nil)?.takeRetainedValue() as? [String: Any],
                  let rows = difference["IOReportChannels"] as? [CFDictionary] else { return nil }
            return summarize(rows)
        }
    }

    private func ensureSubscribed() -> Bool {
        if subscription != nil { return true }
        // Either one is worth having without the other.
        let groups = [("CPU Stats", "CPU Core Performance States"), ("GPU Stats", "GPU Performance States")].compactMap { group, subgroup in
            copyGroup(group as CFString, subgroup as CFString, 0, 0, 0)?.takeRetainedValue() as NSDictionary?
        }
        guard let merged = groups.first?.mutableCopy() as? NSMutableDictionary else { return false }
        merged["IOReportChannels"] = groups.flatMap { $0["IOReportChannels"] as? [Any] ?? [] }
        var output: Unmanaged<CFMutableDictionary>?
        guard let created = createSubscription(nil, merged as CFMutableDictionary, &output, 0, nil),
              let channels = output?.takeRetainedValue() else { return false }
        subscription = created
        subscribed = channels
        tables = Self.readTables()
        return true
    }

    /// The letter of a core channel: `PCPU0`, on an Ultra `DIE_0_ECPU_CPU0`, on M6 `PACC0_MCPU2`.
    static func clusterLetter(channel name: String) -> Character? {
        CPUTopology.letters.first { name.contains("\($0)CPU") }
    }

    private func summarize(_ rows: [CFDictionary]) -> FrequencySnapshot {
        var cores: [Character: [Int64]] = [:], gpu: [Int64] = []
        for row in rows {
            guard let name = channelName(row)?.takeUnretainedValue() as String? else { continue }
            let count = stateCount(row)
            if name == "GPUPH" {
                gpu = accumulate(gpu, row: row, count: count, skipIdle: false)
            } else if let letter = Self.clusterLetter(channel: name) {
                cores[letter] = accumulate(cores[letter] ?? [], row: row, count: count, skipIdle: true)
            }
        }
        var coreMHz: [CPUCoreKind: Double] = [:]
        for (letter, residencies) in cores {
            guard let kind = clusterKinds[letter], let table = tables?.cores(letter, of: Set(cores.keys), states: residencies.count) else { continue }
            coreMHz[kind] = FrequencyMath.average(residencies: residencies, table: table)
        }
        return FrequencySnapshot(
            coreMHz: coreMHz,
            gpuMHz: tables?.gpu(states: gpu.count).flatMap { FrequencyMath.average(residencies: gpu, table: $0) }
        )
    }

    /// CPU channels list DOWN and IDLE before the active states, so they are skipped to line up with the table.
    private func accumulate(_ sums: [Int64], row: CFDictionary, count: Int32, skipIdle: Bool) -> [Int64] {
        var result = sums
        var slot = 0
        for index in 0..<count {
            if skipIdle, let name = stateName(row, index)?.takeUnretainedValue() as String?, name == "DOWN" || name == "IDLE" {
                continue
            }
            let value = residency(row, index)
            if slot < result.count { result[slot] += value } else { result.append(value) }
            slot += 1
        }
        return result
    }

    /// The tables are properties of `pmgr`, on M6 of `pmgr-child`.
    private static func readTables() -> FrequencyTables {
        var found: [String: Data] = [:]
        for node in ["pmgr", "pmgr-child"] {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching(node))
            guard service != 0 else { continue }
            defer { IOObjectRelease(service) }
            var unmanaged: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let properties = unmanaged?.takeRetainedValue() as? [String: Any] else { continue }
            found.merge(properties.compactMapValues { $0 as? Data }) { first, _ in first }
        }
        return FrequencyTables(found)
    }
}
