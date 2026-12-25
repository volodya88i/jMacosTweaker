import XCTest
@testable import Core

final class CoreKindTests: XCTestCase {
    func testLettersMeanWhatMacOSCallsTheLevels() {
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "E"], levels: ["Performance", "Efficiency"]), ["P": .performance, "E": .efficiency], "M1 to M4")
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "E"], levels: ["Super", "Efficiency"]), ["P": .superCore, "E": .efficiency], "M5")
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "M"], levels: ["Super", "Performance"]), ["P": .superCore, "M": .performance], "M5 Pro and Max")
        XCTAssertEqual(
            CPUTopology.kinds(of: ["E", "M", "P"], levels: ["Super", "Performance", "Efficiency"]),
            ["P": .superCore, "M": .performance, "E": .efficiency], "M6"
        )
    }

    func testUnknownLevelNamesKeepTheOldMeaning() {
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "E"], levels: ["Standard"]), ["P": .performance, "E": .efficiency])
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "E"], levels: []), ["P": .performance, "E": .efficiency])
        XCTAssertEqual(CPUTopology.kinds(of: ["P", "M"], levels: ["Turbo", "Performance"]), ["P": .performance, "M": .unknown], "no guess about a new type")
        XCTAssertEqual(CPUTopology.kinds(of: [], levels: ["Standard"]), [:], "a virtual machine")
    }

    func testChannelNamesOfEveryChip() {
        for (name, letter) in ["ECPU0": "E", "PCPU3": "P", "MCPU5": "M", "DIE_1_ECPU_CPU0": "E", "DIE_0_PCPU1_CPU2": "P", "EACC_ECPU4": "E", "PACC0_PCPU1": "P", "PACC0_MCPU2": "M"] {
            XCTAssertEqual(FrequencyReader.clusterLetter(channel: name), Character(letter), name)
        }
        XCTAssertNil(FrequencyReader.clusterLetter(channel: "GPUPH"))
        XCTAssertNil(FrequencyReader.clusterLetter(channel: "PCPM"))
    }
}

final class FrequencyTableTests: XCTestCase {
    /// The first half of every entry in the tables of a Mac16,8.
    private static let m4Pro: [String: [UInt32]] = [
        "voltage-states1": [64250, 46678, 36653, 31030, 27863, 25883, 25283],
        "voltage-states5": [52012, 43343, 36408, 31386, 27863, 25051, 22850, 21167, 19859, 18897, 18083, 17448, 17013, 16701, 16400, 16205, 15968, 14840, 14524],
        "voltage-states9": [0, 338000000, 618000000, 796000000, 924000000, 952000000, 1056000000, 1062000000, 1182000000, 1182000000, 1312000000, 1242000000, 1380000000, 1326000000, 1470000000, 1578000000],
        "voltage-states1-sram": [1020000, 1404000, 1788000, 2112000, 2352000, 2532000, 2592000],
        "voltage-states5-sram": [1260000, 1512000, 1800000, 2088000, 2352000, 2616000, 2868000, 3096000, 3300000, 3468000, 3624000, 3756000, 3852000, 3924000, 3996000, 4044000, 4104000, 4416000, 4512000],
        "voltage-states13": [52012, 43343, 36408, 31386, 27863, 25051, 22850, 21167, 19859, 18897, 18083, 17448, 17013, 16701, 16400, 16205, 15968, 14840, 14524],
        "voltage-states2": [1, 1, 1, 1, 1, 1],
        "voltage-states11": [1, 1, 1],
        "voltage-states14": [0, 338000000, 618000000, 796000000, 924000000, 952000000, 1056000000, 1062000000, 1182000000, 1182000000, 1312000000, 1242000000, 1380000000, 1326000000, 1470000000, 1578000000],
        "voltage-states28": [801000000, 1602000000, 2004000000, 2004000000],
    ]

    private func table(_ values: [UInt32]) -> Data {
        values.reduce(into: Data()) { data, value in
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            data.append(Data(count: 4))
        }
    }

    private func clusters(_ entries: [(table: UInt8, rank: UInt8)]) -> Data {
        entries.reduce(into: Data()) { $0.append(contentsOf: [$1.table, $1.rank, 0, 0, 0, 0, 0, 0]) }
    }

    private func top(_ table: [Double?]?) -> Double { table?.last.flatMap { $0 } ?? 0 }

    func testM4Pro() {
        let tables = FrequencyTables(Self.m4Pro.mapValues(table))
        XCTAssertEqual(top(tables.cores("P", of: ["P", "E"], states: 19)), 4512, accuracy: 1)
        XCTAssertEqual(top(tables.cores("E", of: ["P", "E"], states: 7)), 2592, accuracy: 1)
        XCTAssertEqual(top(tables.gpu(states: 16)), 1578, accuracy: 1)
        XCTAssertNil(tables.cores("P", of: ["P", "E"], states: 20), "no table has as many states")
    }

    func testSRAMTablesInKilohertzAndHertz() {
        let kilohertz = FrequencyTables(["voltage-states5": table([0, 0]), "voltage-states5-sram": table([1_260_000, 4_512_000])])
        XCTAssertEqual(top(kilohertz.cores("P", of: ["P", "E"], states: 2)), 4512, accuracy: 0.1, "the plain table holds only zeros")
        let hertz = FrequencyTables(["voltage-states5-sram": table([600_000_000, 3_204_000_000])])
        XCTAssertEqual(top(hertz.cores("P", of: ["P", "E"], states: 2)), 3204, accuracy: 0.1)
    }

    func testClusterListNamesTheTables() {
        let tables = FrequencyTables([
            "voltage-states5-sram": table([1_308_000, 4_608_000]), "voltage-states23-sram": table([1_344_000, 4_380_000]),
            "acc-clusters": clusters([(5, 2), (23, 1), (23, 1)]),
        ])
        XCTAssertEqual(top(tables.cores("P", of: ["P", "M"], states: 2)), 4608, accuracy: 0.1, "M5 Max super cores")
        XCTAssertEqual(top(tables.cores("M", of: ["P", "M"], states: 2)), 4380, accuracy: 0.1, "M5 Max performance cores")
    }

    func testM6SharesOneTableBetweenItsFastCores() {
        let tables = FrequencyTables(["voltage-states1-sram": table([972_000, 2_000_000, 2_940_000]), "voltage-states5-sram": table([1_440_000, 4_788_000])])
        let all: Set<Character> = ["P", "M", "E"]
        XCTAssertEqual(top(tables.cores("P", of: all, states: 2)), 4788, accuracy: 0.1)
        XCTAssertEqual(top(tables.cores("M", of: all, states: 2)), 4788, accuracy: 0.1)
        XCTAssertEqual(top(tables.cores("E", of: all, states: 3)), 2940, accuracy: 0.1)
    }

    func testAnUnnumberedTableIsUsedOnlyWhenThereIsOneAnswer() {
        let one = FrequencyTables(["voltage-states40-sram": table([1_000_000, 4_000_000]), "voltage-states9": table([400_000_000, 1_500_000_000])])
        XCTAssertEqual(top(one.cores("P", of: ["P", "E"], states: 2)), 4000, accuracy: 0.1, "and never the GPU's")
        let two = FrequencyTables(["voltage-states40-sram": table([1_000_000, 4_000_000]), "voltage-states41-sram": table([1_000_000, 3_000_000])])
        XCTAssertNil(two.cores("P", of: ["P", "E"], states: 2))
    }
}

final class GPULoadTests: XCTestCase {
    func testTheBusiestOfSeveralGPUsCounts() throws {
        let integrated: [String: Any] = ["Device Utilization %": 3], discrete: [String: Any] = ["GPU Activity(%)": 64]
        XCTAssertEqual(try XCTUnwrap(GPUReader.busiest([integrated, discrete])).device, 0.64, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(GPUReader.busiest([[:], integrated])).device, 0.03, accuracy: 0.001, "one without figures")
        XCTAssertNil(GPUReader.busiest([[:]]))
        XCTAssertNil(GPUReader.busiest([]))
    }
}

final class NetworkCounterTests: XCTestCase {
    func testANewInterfaceIsNotTraffic() {
        XCTAssertEqual(ThroughputMath.rate(new: ["en0": 3000, "en7": 5_000_000_000], old: ["en0": 1000], seconds: 2), 1000)
    }

    func testARestartedCounterIsNotTraffic() {
        XCTAssertEqual(ThroughputMath.rate(new: ["en0": 3000, "en7": 10], old: ["en0": 1000, "en7": 4_000_000], seconds: 2), 1000)
    }

    func testCountersAboveFourGigabytesKeepCounting() {
        XCTAssertEqual(ThroughputMath.rate(new: ["en0": 4_294_967_396], old: ["en0": 4_294_967_196], seconds: 1), 200)
    }
}

final class StaleRateTests: XCTestCase {
    func testARateStartsOverAfterAPause() {
        var plan = SamplePlan()
        let demand = SampleDemand(sources: [.cpu, .temperatureSummary], interval: 2)
        plan.update(demands: [demand], multiplier: 1, now: 0)
        let first = plan.takeDue(now: 0)
        XCTAssertEqual(plan.restart(first, now: 0), [.cpu], "nothing to compare with yet")
        XCTAssertEqual(plan.nextFire ?? 0, SamplePlan.warmUp, accuracy: 0.001, "the first figure does not wait a whole interval")

        XCTAssertEqual(plan.takeDue(now: 0.5), [.cpu])
        XCTAssertEqual(plan.restart([.cpu], now: 0.5), [])
        XCTAssertEqual(plan.takeDue(now: 2), [.cpu, .temperatureSummary], "back in step with the others")
        XCTAssertEqual(plan.restart([.cpu, .temperatureSummary], now: 2), [])

        plan.update(demands: [], multiplier: 1, now: 3)
        plan.update(demands: [demand], multiplier: 1, now: 600)
        let due = plan.takeDue(now: 600)
        XCTAssertEqual(plan.restart(due, now: 600), [.cpu], "ten minutes are not the load right now")
    }

    func testAShortGapIsStillOneMeasurement() {
        var plan = SamplePlan()
        plan.update(demands: [SampleDemand(sources: [.network], interval: 2)], multiplier: 1, now: 0)
        _ = plan.restart(plan.takeDue(now: 0), now: 0)
        _ = plan.restart(plan.takeDue(now: 0.5), now: 0.5)
        XCTAssertEqual(plan.restart(plan.takeDue(now: 6), now: 6), [], "a late timer")
    }

    func testAFasterRequestDuringTheFirstMeasurementIsKept() {
        var plan = SamplePlan()
        plan.update(demands: [SampleDemand(sources: [.cpu], interval: 60)], multiplier: 1, now: 0)
        _ = plan.restart(plan.takeDue(now: 0), now: 0)
        plan.update(demands: [SampleDemand(sources: [.cpu], interval: 1)], multiplier: 1, now: 0.3)
        XCTAssertEqual(plan.takeDue(now: 0.3), [.cpu])
        XCTAssertEqual(plan.nextFire ?? 0, 1.3, accuracy: 0.001, "not after the old minute")
    }
}
