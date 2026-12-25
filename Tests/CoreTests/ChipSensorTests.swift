@testable import Core
import Shared
import XCTest

/// SMC with a fixed key list whose values the test sets. Every key is a `flt `.
private final class FakeSMC: SMCReading, @unchecked Sendable {
    var values: [String: Double]
    var fails = false
    private(set) var reads = 0

    init(_ values: [String: Double]) { self.values = values }

    private var keys: [String] { values.keys.sorted() }

    func keyCount() throws(SMCError) -> Int {
        guard !fails else { throw .callFailed(1) }
        return values.count
    }

    func key(at index: Int) throws(SMCError) -> SMCKey {
        guard keys.indices.contains(index), let key = SMCKey(string: keys[index]) else { throw .keyNotFound("\(index)") }
        return key
    }

    func info(for key: SMCKey) throws(SMCError) -> SMCKeyInfo {
        guard !fails, values[key.description] != nil else { throw .keyNotFound(key.description) }
        return SMCKeyInfo(size: 4, type: "flt ", attributes: 0x80)
    }

    func read(_ key: SMCKey) throws(SMCError) -> SMCRawValue {
        reads += 1
        let info = try info(for: key)
        let bits = Float32(values[key.description] ?? 0).bitPattern
        return SMCRawValue(info: info, bytes: (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
    }
}

private final class FakeHID: HIDSensorReading, @unchecked Sendable {
    var temperatures: [String: Double] = [:]
    var current = 0.0

    func services(kind: HIDSensorKind) -> [HIDServiceName] {
        switch kind {
        case .temperature: temperatures.keys.sorted().map { HIDServiceName(name: $0, ordinal: 0) }
        case .current: [HIDServiceName(name: "PMU iload", ordinal: 0)]
        case .voltage: []
        }
    }

    func read(kind: HIDSensorKind, identities: Set<String>?) -> [HIDServiceReading] {
        services(kind: kind).filter { identities?.contains($0.identity) ?? true }.map { service in
            HIDServiceReading(service: service, value: kind == .temperature ? temperatures[service.name] ?? .nan : current)
        }
    }
}

private final class Clock: @unchecked Sendable {
    var now: TimeInterval = 0
}

/// Three samples recorded on Mac16,8 with one busy thread, three sites of each P cluster. The busy thread moves between
/// the clusters, and the other one sleeps.
private enum M4ProSample {
    static let efficiency = ["Te04": 62.99, "Te05": 68.79, "Te06": 73.64, "Te0R": 63.25, "Te0S": 68.85, "Te0T": 72.08]
    static let firstAwake = ["Tp00": 70.65, "Tp01": 76.85, "Tp02": 85.22, "Tp0C": 72.96, "Tp0D": 78.46, "Tp0E": 92.73, "Tp0u": 64.82, "Tp0v": 74.02, "Tp0w": 76.27]
    static let firstAsleep = ["Tp00": -4, "Tp01": 2.2, "Tp02": 0, "Tp0C": -4, "Tp0D": 1.5, "Tp0E": 0, "Tp0u": -4, "Tp0v": 5.2, "Tp0w": 0]
    static let secondAwake = ["Tp1i": 70.35, "Tp1j": 76.55, "Tp1k": 84.89, "Tp27": 70.19, "Tp28": 75.69, "Tp29": 91.34, "Tp2V": 65.38, "Tp2W": 74.58, "Tp2X": 76.39]
    static let secondAsleep = secondAwake.mapValues { _ in 40.0 }

    static func merge(_ parts: [String: Double]...) -> [String: Double] {
        parts.reduce(into: [:]) { $0.merge($1) { $1 } }
    }
}

private func summary(_ sampler: SensorSampler, full: Bool = false) -> TemperatureSummary {
    let readings = sampler.sampleTemperatures(full: full)
    let groups = Dictionary(uniqueKeysWithValues: sampler.descriptors().map { ($0.id, $0.group) })
    return TemperatureSummary.make(readings: readings) { groups[$0] }
}

private func sampler(_ values: [String: Double], _ chip: String) -> SensorSampler {
    SensorSampler(smc: FakeSMC(values), hid: nil, chip: ChipSensors(chip), clock: { 0 })
}

final class CPUCoverageTests: XCTestCase {
    func testTheFirstClusterCountsAsPerformanceCores() {
        let values = M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAwake, M4ProSample.secondAsleep)
        let result = summary(sampler(values, "Apple M4 Pro"))
        XCTAssertEqual(result.cpuHottest ?? 0, 92.73, accuracy: 0.01, "the efficiency cores alone say 73.6")
        XCTAssertEqual(result.performanceAverage ?? 0, (70.65 + 72.96 + 64.82) / 3, accuracy: 0.01, "readings only, no offset or hotspot keys")
        XCTAssertEqual(result.cpuAverage ?? 0, (70.65 + 72.96 + 64.82 + 62.99 + 63.25) / 5, accuracy: 0.01)
        XCTAssertTrue(result.coversCPU)
    }

    func testTheFigureStaysWhenTheWorkMovesToTheOtherCluster() {
        let smc = FakeSMC(M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAwake, M4ProSample.secondAsleep))
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M4 Pro"), clock: { 0 })
        XCTAssertEqual(summary(sampler).cpuHottest ?? 0, 92.73, accuracy: 0.01)
        smc.values = M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAsleep, M4ProSample.secondAwake)
        let moved = summary(sampler)
        XCTAssertEqual(moved.cpuHottest ?? 0, 91.34, accuracy: 0.01)
        XCTAssertGreaterThan(moved.performanceAverage ?? 0, 60)
    }

    /// The maximum already holds what the offset and hotspot keys say, so they need not be read for a summary.
    func testTheMaximumStandsInForTheHotspotKeys() {
        let smc = FakeSMC(M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAwake, M4ProSample.secondAsleep, ["TCMz": 92.73, "TCMb": 78.46]))
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M4 Pro"), clock: { 0 })
        _ = sampler.descriptors()
        let before = smc.reads
        XCTAssertEqual(summary(sampler).cpuHottest ?? 0, 92.73, accuracy: 0.01)
        XCTAssertEqual(smc.reads - before, 1 + 2 + 6, "the maximum, two efficiency and six performance sites")
    }

    /// While a cluster sleeps, its 40.0 takes part in the maximum. So 40.0 is a bound, not a temperature.
    func testExactlyFortyIsNeverShown() {
        let cool = M4ProSample.efficiency.mapValues { $0 - 35 }
        let asleep = M4ProSample.merge(cool, M4ProSample.firstAsleep, M4ProSample.secondAsleep, ["TCMz": 40, "TCMb": 40])
        let result = summary(sampler(asleep, "Apple M4 Pro"))
        XCTAssertEqual(result.cpuHottest ?? 0, 38.64, accuracy: 0.01, "the hottest key of the cores that are awake")
        XCTAssertTrue(result.coversCPU)

        let onlyMaximum = summary(sampler(["TCMz": 40], "Apple M9"))
        XCTAssertNil(onlyMaximum.cpuHottest)
        XCTAssertTrue(onlyMaximum.coversCPU)
        XCTAssertEqual(onlyMaximum.value(for: .cpuHottest), 40, "a curve may go by the bound, it never understates")
    }

    /// With a P core awake below 40 °C, its hotspot key is not in the maximum either.
    func testACoolAwakeClusterIsReadInFull() {
        let cool = M4ProSample.firstAwake.mapValues { $0 - 53 }
        let values = M4ProSample.merge(M4ProSample.efficiency.mapValues { $0 - 45 }, cool, M4ProSample.secondAsleep, ["TCMz": 40])
        let sampler = sampler(values, "Apple M4 Pro")
        XCTAssertEqual(summary(sampler, full: false).cpuHottest ?? 0, 39.73, accuracy: 0.01)
        XCTAssertEqual(summary(sampler, full: true).cpuHottest ?? 0, 39.73, accuracy: 0.01)
    }

    func testAClusterThatWakesUpJoinsTheAverageAtOnce() {
        let smc = FakeSMC(M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAsleep, ["TCMz": 73.64]))
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M4 Pro"), clock: { 0 })
        XCTAssertNil(summary(sampler).performanceAverage)
        smc.values.merge(M4ProSample.firstAwake) { $1 }
        XCTAssertEqual(summary(sampler).performanceAverage ?? 0, 69.48, accuracy: 0.01)
    }

    func testAllFastCoresAsleepIsCovered() {
        // An M3 without the SMC's own maximum, idle since the app started.
        let idle = ["Te05": 41.0, "Te0P": 42, "Tp05": -4, "Tp0L": -4, "Tp0b": 40, "Tp0r": 0]
        let sleeping = summary(sampler(idle, "Apple M3"))
        XCTAssertTrue(sleeping.coversCPU, "the sensors exist and are silent")
        XCTAssertEqual(sleeping.cpuHottest, 42)

        let awake = summary(sampler(idle.merging(["Tp05": 71]) { $1 }, "Apple M3"))
        XCTAssertTrue(awake.coversCPU)
        XCTAssertEqual(awake.cpuHottest, 71)
    }

    func testCoresThatWakeUpAreCoveredAtOnce() {
        let smc = FakeSMC(["Te05": 41, "Tp05": 0, "Tp0L": 0, "Tp0b": 0, "Tp0r": 0])
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M3"), clock: { 0 })
        XCTAssertTrue(summary(sampler).coversCPU)
        smc.values.merge(["Tp05": 80, "Tp0L": 81, "Tp0b": 82, "Tp0r": 83]) { $1 }
        let result = summary(sampler)
        XCTAssertTrue(result.coversCPU, "well before the next check for sleeping sensors")
        XCTAssertEqual(result.cpuHottest, 83)
    }

    func testEfficiencyCoresOrGPUAloneAreNotCoverage() {
        XCTAssertFalse(summary(sampler(["Te05": 60, "Te0P": 61], "Apple M3")).coversCPU)
        XCTAssertFalse(summary(sampler(["Tg04": 60, "Tg05": 66, "TB0T": 30], "Apple M4 Pro")).coversCPU)
        XCTAssertFalse(summary(sampler([:], "Apple M4 Pro")).coversCPU)
    }

    func testBrokenCoreKeysAreNotSleepingCores() {
        XCTAssertFalse(summary(sampler(["Te05": 60, "Tp05": -9200, "Tp0L": -9200, "Tp0b": 200, "Tp0r": 200], "Apple M3")).coversCPU)
        XCTAssertFalse(summary(sampler(["Te05": 60, "Tp05": 0, "Tp0L": -9200, "Tp0b": 200, "Tp0r": 200], "Apple M3")).coversCPU, "one of four")
    }

    func testAnSMCThatStopsAnsweringIsNotCoverage() {
        let smc = FakeSMC(M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAwake, ["TCMz": 92.7]))
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M4 Pro"), clock: { 0 })
        XCTAssertTrue(summary(sampler).coversCPU)
        smc.fails = true
        let result = summary(sampler)
        XCTAssertFalse(result.coversCPU)
        XCTAssertNil(result.value(for: .cpuHottest))
    }

    func testAnImplausibleMaximumIsNotCoverage() {
        XCTAssertFalse(summary(sampler(["TCMz": 0, "TB0T": 30], "Apple M9")).coversCPU)
        let second = summary(sampler(["TCMz": 0, "TCMb": 55], "Apple M9"))
        XCTAssertTrue(second.coversCPU)
        XCTAssertEqual(second.cpuHottest, 55, "TCMb where TCMz says nothing")
    }

    /// One source calls this key the charger on the MacBook Neo.
    func testTheMaximumIsNotTrustedOnTheMacBookNeo() {
        let neo = summary(sampler(["TCMz": 95, "Te05": 50, "Tp01": 61, "Tp05": 62, "Tp09": 60, "Tp0D": 59, "Tp0t": 88], "Apple A18 Pro"))
        XCTAssertEqual(neo.cpuHottest, 62)
        XCTAssertTrue(neo.coversCPU)
        XCTAssertFalse(summary(sampler(["TCMz": 95], "Apple A18 Pro")).coversCPU)
    }

    func testAnUnknownMacGetsOneValueOrNone() {
        let known = sampler(["TCMz": 71, "Tp0Q": 65, "Te0Q": 50, "TB0T": 30], "Apple M9")
        XCTAssertEqual(summary(known).cpuHottest, 71)
        XCTAssertEqual(known.descriptors().map(\.name), ["CPU, hottest", "Battery TB0T"], "core keys of unknown meaning stay out")
        XCTAssertEqual(SensorCuration.curated(from: known.descriptors()).map(\.name), ["CPU, hottest", "Battery"])

        let intel = summary(sampler(["TC0P": 60, "Tp0Q": 65], "Intel(R) Core(TM) i7-8750H CPU @ 2.20GHz"))
        XCTAssertNil(intel.cpuHottest)
        XCTAssertFalse(intel.coversCPU)
    }

    /// Where the Mac has core sensors, the maximum is not a second row for the same thing.
    func testTheMaximumIsNotListedNextToCoreSensors() {
        let values = M4ProSample.merge(M4ProSample.efficiency, M4ProSample.firstAwake, ["TCMz": 92.73, "TCMb": 78.46, "Tpx0": 92.73])
        let names = sampler(values, "Apple M4 Pro").descriptors().map(\.name)
        XCTAssertEqual(names.count, 15)
        XCTAssertFalse(names.contains { $0.contains("TCM") || $0.contains("Tpx") || $0 == "CPU, hottest" })
    }

    func testCPUSensorsFromHIDShowButProveNothing() {
        let hid = FakeHID()
        hid.temperatures = ["pACC MTR Temp Sensor2": 58, "eACC MTR Temp Sensor0": 44, "GPU MTR Temp Sensor1": 47]
        let result = summary(SensorSampler(smc: nil, hid: hid, chip: ChipSensors(""), clock: { 0 }))
        XCTAssertEqual(result.cpuHottest, 58)
        XCTAssertEqual(result.gpu, 47)
        XCTAssertFalse(result.coversCPU)
    }
}

final class ChipSensorTests: XCTestCase {
    private func group(_ key: String, _ chip: String) -> SensorGroup {
        SensorCatalog.group(smcKey: key, chip: ChipSensors(chip))
    }

    func testTheSameKeyMeansDifferentCoresOnDifferentChips() {
        XCTAssertEqual(group("Tp00", "Apple M1 Max"), .cpuPerformance)
        XCTAssertEqual(group("Tp00", "Apple M4 Pro"), .cpuPerformance)
        XCTAssertEqual(group("Tp00", "Apple M5"), .cpuSuper)
        XCTAssertEqual(group("Tp00", "Apple M5 Max"), .cpuSuper)
        XCTAssertEqual(group("Tm00", "Apple M5 Max"), .cpuPerformance)
        XCTAssertEqual(group("Tp0z", "Apple M6"), .cpu, "super or performance, not established")
        XCTAssertEqual(group("Tp00", "Apple M9"), .other)
        XCTAssertEqual(group("TB0T", "Apple M9"), .battery)
    }

    func testKeysOfUnknownMeaningAreNotListed() {
        for (key, chip) in [("Tp3O", "Apple M4"), ("Te06", "Apple M3 Max"), ("Tf06", "Apple M3 Max"), ("Tp0t", "Apple A18 Pro"), ("Tf14", "Apple M5 Pro")] {
            XCTAssertFalse(SensorCatalog.isListedTemperatureKey(key, chip: ChipSensors(chip)), "\(key) on \(chip)")
        }
    }

    func testTheAmbientEstimateIsListedAndNeverCounted() {
        let ambient = sampler(["TAOL": 24.2, "TB0T": 30], "Apple M4 Pro")
        XCTAssertEqual(ambient.descriptors().map(\.name), ["Ambient (estimate) TAOL", "Battery TB0T"])
        XCTAssertEqual(SensorCuration.curated(from: ambient.descriptors()).map(\.name), ["Battery"], "full list only")
        XCTAssertEqual(summary(ambient, full: true).hottest, 30)
    }

    func testOneReadingPerSite() throws {
        let m4Pro = ChipSensors("Apple M4 Pro").keys
        XCTAssertEqual(m4Pro.count, 118, "every core and GPU key of Mac16,8")
        XCTAssertEqual(m4Pro.values.count { $0.group == .cpuPerformance && $0.isReading }, 30)
        XCTAssertEqual(m4Pro["Tp1z"], .init(group: .cpuPerformance, isReading: false))
        XCTAssertEqual(m4Pro["Tp20"], .init(group: .cpuPerformance, isReading: false), "third key of the site that starts at Tp1y")
        XCTAssertEqual(ChipSensors("Apple M4 Max").keys.values.count { $0.group == .gpu }, 33)
        XCTAssertEqual(ChipSensors("Apple M1").keys["Tp5z"], .init(group: .cpuPerformance, isReading: false))
    }

    /// Four characters each, and no key in two groups. A slip in the table would otherwise show up on somebody else's Mac.
    func testEveryChipHasUsableKeys() {
        let chips = ["M1", "M1 Pro", "M1 Max", "M2", "M2 Pro", "M2 Max", "M3", "M3 Pro", "M3 Max", "M4", "M4 Pro", "M4 Max", "M5", "M5 Pro", "M5 Max", "M6"]
        for chip in chips.map({ "Apple \($0)" }) + ["Apple A18 Pro"] {
            let known = ChipSensors(chip)
            XCTAssertTrue(known.keys.keys.allSatisfy { SMCKey(string: $0) != nil && $0.count == 4 && $0.hasPrefix("T") }, chip)
            XCTAssertTrue([.cpuPerformance, .cpuSuper, .cpu].contains { known.knows($0) }, chip)
            XCTAssertEqual(known.trustsMaximum, chip != "Apple A18 Pro", chip)
        }
        XCTAssertFalse(ChipSensors("Apple M5 Pro").knows(.cpuEfficiency), "these chips have none")
        XCTAssertFalse(ChipSensors("Apple M1 Ultra").knows(.cpuPerformance), "nobody has tested one")
    }

    /// One sample per chip with its fast cores at 70 and up. Before, all of these showed no fast core or only a few.
    func testFastCoresAreSeenOnEveryChip() {
        let samples: [(String, [String: Double])] = [
            ("Apple M1", ["Te0a": 50, "Te0b": 55, "Tp2a": 70, "Tp2b": 75, "Tp9a": 72, "Tp9z": 88]),
            ("Apple M1 Pro", ["Te00": 50, "Te01": 63, "Tp00": 70, "Tp02": 85, "Tp0K": 71, "Tp0c": 88]),
            ("Apple M2", ["Te04": 50, "Tp00": 70, "Tp0q": 74, "Tp0s": 88]),
            ("Apple M2 Max", ["Te04": 50, "Tp00": 70, "Tp1A": 71, "Tp1u": 88]),
            ("Apple M3", ["Te05": 50, "Tp05": 70, "Tp0r": 88]),
            ("Apple M3 Pro", ["Te05": 50, "Tp0V": 70, "Tp1J": 88]),
            ("Apple M4", ["Te04": 50, "Tp00": 70, "Tp1Q": 74, "Tp1S": 88]),
            ("Apple M5", ["Te04": 50, "Tp00": 70, "Tp1E": 88]),
            ("Apple M5 Pro", ["Tm00": 72, "Tm2L": 88, "Tp00": 70])
        ]
        for (chip, values) in samples {
            let result = summary(sampler(values, chip))
            XCTAssertEqual(result.cpuHottest, 88, chip)
            XCTAssertTrue(result.coversCPU, chip)
        }
        // Core type unknown, so the values show, but only the SMC's own maximum can vouch for them.
        XCTAssertEqual(summary(sampler(["Te07": 50, "Tp05": 70, "Tp0z": 88], "Apple M6")).cpuHottest, 88)
        XCTAssertFalse(summary(sampler(["Te07": 50, "Tp05": 70, "Tp0z": 88], "Apple M6")).coversCPU)
        XCTAssertTrue(summary(sampler(["Te07": 50, "Tp05": 70, "Tp0z": 88, "TCMb": 90], "Apple M6")).coversCPU)
    }

    /// The E cluster of an M1 Pro asleep: the reading is 0.0 and the offset key 13.4, which looks like a cold sensor.
    func testAnOffsetWithoutAReadingIsNoTemperature() {
        let result = summary(sampler(["Te00": 0, "Te01": 13.4, "Te02": 0, "Tp00": 0, "TB0T": 25], "Apple M1 Pro"), full: true)
        XCTAssertNil(result.cpuHottest)
        XCTAssertTrue(result.coversCPU)
    }

    func testRowsNameTheCoreTypes() {
        func rows(_ values: [String: Double], _ chip: String) -> [String] {
            SensorCuration.curated(from: sampler(values, chip).descriptors()).map(\.name)
        }
        XCTAssertEqual(rows(["Tm00": 60, "Tm0C": 61, "Tp00": 70, "Tp0C": 71], "Apple M5 Pro"), [
            "Super cores, average", "Super cores, hottest", "Performance cores, average", "Performance cores, hottest"
        ])
        XCTAssertEqual(rows(["Te07": 50, "Te08": 51, "Tp05": 70, "Tp07": 71], "Apple M6"), [
            "CPU, average", "CPU, hottest", "Efficiency cores, average", "Efficiency cores, hottest"
        ])
    }

    func testAverageRowsLeaveOutOffsetAndHotspotKeys() throws {
        let values = M4ProSample.merge(M4ProSample.firstAwake, M4ProSample.secondAwake)
        let rows = SensorCuration.curated(from: sampler(values, "Apple M4 Pro").descriptors())
        let average = try XCTUnwrap(rows.first { $0.name == "Performance cores, average" })
        XCTAssertEqual(Set(average.members), Set(["Tp00", "Tp0C", "Tp0u", "Tp1i", "Tp27", "Tp2V"].compactMap(SMCKey.init(string:)).map(SensorID.smc)))
        let hottest = try XCTUnwrap(rows.first { $0.name == "Performance cores, hottest" })
        XCTAssertEqual(hottest.members.count, 18)
        // One cluster asleep, and one value of the other rejected.
        let present: [SensorID: Double] = [.smc("Tp00"): 70, .smc("Tp0C"): 72]
        XCTAssertEqual(average.value(from: present), 71)
        XCTAssertNil(average.value(from: [.smc("Tp00"): 70]))
    }
}

final class SensorDiscoveryTests: XCTestCase {
    func testHIDServicesAreSearchedAgainOnlyWhenTheyMayHaveChanged() {
        var search = HIDSearch()
        XCTAssertTrue(search.isDue(now: 0, slept: 0, isEmpty: true, lost: false), "first use")
        XCTAssertFalse(search.isDue(now: 5, slept: 0, isEmpty: true, lost: true), "too soon")
        XCTAssertTrue(search.isDue(now: 10, slept: 0, isEmpty: true, lost: false), "nothing found yet")
        XCTAssertFalse(search.isDue(now: 60, slept: 0, isEmpty: false, lost: false), "all well")
        XCTAssertTrue(search.isDue(now: 70, slept: 0, isEmpty: false, lost: true), "a sensor went silent")
        XCTAssertTrue(search.isDue(now: 90, slept: 3600, isEmpty: false, lost: false), "the Mac slept")
        XCTAssertFalse(search.isDue(now: 200, slept: 3600, isEmpty: false, lost: false))
    }

    func testAReplacedHIDServiceTakesOverTheOldNumber() {
        let first = HIDSearch.number([(11, "PMU tdie1"), (12, "PMU tdie1"), (13, "NAND CH0 temp"), (14, "PMU tdie1")], known: [:])
        XCTAssertEqual(first, [0, 1, 0, 2])
        // The middle one was replaced, and the list came back in another order.
        let second = HIDSearch.number([(99, "PMU tdie1"), (14, "PMU tdie1"), (11, "PMU tdie1"), (13, "NAND CH0 temp")], known: [11: 0, 12: 1, 13: 0, 14: 2])
        XCTAssertEqual(second, [1, 2, 0, 0])
    }

    func testAFailedFirstReadIsTriedAgain() {
        let smc = FakeSMC(["Te04": 35, "Tp00": 45])
        smc.fails = true
        let clock = Clock()
        let sampler = SensorSampler(smc: smc, hid: nil, chip: ChipSensors("Apple M4 Pro"), clock: { clock.now })
        XCTAssertTrue(sampler.descriptors().isEmpty)
        smc.fails = false
        clock.now += SensorSampler.dormantRecheck
        XCTAssertEqual(sampler.sampleTemperatures(full: false).filter { $0.id != .cpuHottest }.count, 2)
        XCTAssertEqual(sampler.descriptors().count, 2)
        XCTAssertGreaterThan(sampler.catalogRevision, 0, "the app fetches the list again")
    }

    func testHIDSensorsThatAppearLaterJoinTheList() {
        let hid = FakeHID(), clock = Clock()
        let sampler = SensorSampler(smc: nil, hid: hid, chip: ChipSensors(""), clock: { clock.now })
        XCTAssertTrue(sampler.descriptors().isEmpty)
        hid.temperatures = ["NAND CH0 temp": 38]
        clock.now += SensorSampler.dormantRecheck
        XCTAssertEqual(summary(sampler).ssd, 38)
        XCTAssertEqual(sampler.descriptors().count, 1)
    }

    func testACurrentSensorThatWakesUpJoinsTheList() {
        let hid = FakeHID()
        let sampler = SensorSampler(smc: nil, hid: hid, chip: ChipSensors(""), clock: { 0 })
        XCTAssertTrue(sampler.descriptors().isEmpty)
        hid.current = 1.5
        XCTAssertEqual(sampler.sampleElectrical().count, 1)
        XCTAssertEqual(sampler.descriptors().map(\.name), ["PMU iload"])
        XCTAssertGreaterThan(sampler.catalogRevision, 0)
        _ = sampler.sampleElectrical()
        XCTAssertEqual(sampler.descriptors().count, 1, "listed once")
    }
}
