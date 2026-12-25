import Core
@testable import HelperCore
import Shared
import XCTest

/// When protection starts and, just as important, when it stops.
final class ProtectionTests: XCTestCase {
    private func summary(cpu: Double? = 50, gpu: Double? = 40, ssd: Double? = 30, battery: Double? = 25, covers: Bool? = nil) -> TemperatureSummary {
        TemperatureSummary(cpuHottest: cpu, cpuAverage: cpu, gpu: gpu, ssd: ssd, battery: battery, coversCPU: covers)
    }

    private func feed(_ supervisor: inout ThermalSupervisor, _ value: TemperatureSummary, _ seconds: ClosedRange<Int>) {
        for second in seconds { supervisor.update(summary: value, now: TimeInterval(second)) }
    }

    func testCPUHeatIsOverOnlyEightDegreesBelowTheLimit() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 101), 0...10)
        feed(&supervisor, summary(cpu: 93), 11...22)
        XCTAssertNotNil(supervisor.reason, "93 °C is not cool enough yet")
        feed(&supervisor, summary(cpu: 91.5), 23...34)
        XCTAssertNil(supervisor.reason, "91.5 °C is")
    }

    func testWarmBatteryDoesNotHoldOnToCPUHeat() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 101, battery: 42), 0...10)
        XCTAssertNotNil(supervisor.reason)
        feed(&supervisor, summary(cpu: 60, battery: 42), 11...21)
        XCTAssertNil(supervisor.reason, "the battery was never too hot, so 42 °C is no reason to go on")
    }

    func testHotBatteryAndSSDHoldTheirOwnProtection() {
        for (hot, warm, cool) in [
            (summary(battery: 51), summary(battery: 42), summary(battery: 39)), (summary(ssd: 76), summary(ssd: 67), summary(ssd: 64))
        ] {
            var supervisor = ThermalSupervisor()
            feed(&supervisor, hot, 0...10)
            XCTAssertNotNil(supervisor.reason)
            feed(&supervisor, warm, 11...25)
            XCTAssertNotNil(supervisor.reason, "still within 10 °C of the limit, with a cool CPU")
            feed(&supervisor, cool, 26...40)
            XCTAssertNil(supervisor.reason)
        }
    }

    func testBoostIsTakenBackAStepAtATimeWhileItStaysWarm() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 101), 0...20)
        let high = supervisor.boostPercent
        XCTAssertGreaterThan(high, 50)
        feed(&supervisor, summary(cpu: 96), 21...50)
        XCTAssertEqual(supervisor.boostPercent, high, "held at first")
        feed(&supervisor, summary(cpu: 96), 51...62)
        XCTAssertEqual(supervisor.boostPercent, high - 25)
        feed(&supervisor, summary(cpu: 96), 63...240)
        XCTAssertNil(supervisor.reason, "96 °C for minutes is not what protection is for")
    }

    func testOneCriticalReadingIsAStrayOne() {
        var supervisor = ThermalSupervisor()
        for second in stride(from: 0, to: 20, by: 2) {
            supervisor.update(summary: summary(cpu: 115), now: TimeInterval(second))
            supervisor.update(summary: summary(cpu: 50), now: TimeInterval(second) + 1)
        }
        XCTAssertNil(supervisor.reason)
    }

    func testTheSameReadingSeenTwiceIsStillOne() {
        var supervisor = ThermalSupervisor()
        supervisor.update(summary: summary(cpu: 115), now: 1)
        supervisor.update(summary: summary(cpu: 115), now: 1.02)
        XCTAssertNil(supervisor.reason, "a request is evaluated right next to a regular tick")
    }

    func testCriticalHeatEndsOnceItIsCool() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 110), 0...1)
        XCTAssertEqual(supervisor.boostPercent, 100)
        feed(&supervisor, summary(cpu: 60), 2...15)
        XCTAssertNil(supervisor.reason)
        XCTAssertEqual(supervisor.boostPercent, 0)
    }

    func testEfficiencyCoresAloneDoNotCoolTheAverageDown() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 101), 0...10)
        feed(&supervisor, summary(cpu: 50, covers: false), 11...15)
        XCTAssertNotNil(supervisor.reason, "what the performance cores do is not known, so nothing says it is cooler")
    }

    func testBatteryHandsFansBackAtItsOwnLimit() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(battery: 54.5), 0...20)
        XCTAssertNil(supervisor.backstop)
        feed(&supervisor, summary(battery: 55.5), 21...31)
        XCTAssertNotNil(supervisor.backstop)
        feed(&supervisor, summary(battery: 47), 32...50)
        XCTAssertNotNil(supervisor.backstop, "not over a moment later")
        feed(&supervisor, summary(battery: 44), 51...62)
        XCTAssertNil(supervisor.backstop)
    }

    func testResetForgetsEverything() {
        var supervisor = ThermalSupervisor()
        feed(&supervisor, summary(cpu: 111), 0...20)
        XCTAssertNotNil(supervisor.reason)
        XCTAssertNotNil(supervisor.backstop)
        supervisor.reset()
        XCTAssertNil(supervisor.reason)
        XCTAssertNil(supervisor.backstop)
        XCTAssertEqual(supervisor.boostPercent, 0)
        supervisor.update(summary: summary(cpu: 111), now: 21)
        XCTAssertNil(supervisor.backstop, "an average needs new readings")
    }

    // MARK: Limits per chip

    func testUnknownChipsGetTheLowestLimits() {
        XCTAssertEqual(ChipThermals.named("Apple M9 Ultra"), .conservative)
        XCTAssertEqual(ChipThermals.named(""), .conservative)
        XCTAssertEqual(ChipThermals.named("Apple M4 Pro").standard, OverheatProtection(enabled: true, sustainedCelsius: 100, criticalCelsius: 108))
        XCTAssertEqual(ChipThermals.conservative.backstop, 110)
    }

    /// macOS itself holds an M4 Max at 105 to 110 °C under full load.
    func testM4MaxMayRunAsHotAsMacOSLetsIt() {
        let chip = ChipThermals.named("Apple M4 Max")
        for (limits, expected) in [(ThermalSupervisor.Limits(chip: chip), false), (ThermalSupervisor.Limits(chip: .conservative), true)] {
            var supervisor = ThermalSupervisor(limits: limits)
            feed(&supervisor, summary(cpu: 109), 0...60)
            XCTAssertEqual(supervisor.isOverriding, expected)
        }
        var supervisor = ThermalSupervisor(limits: .init(chip: chip))
        feed(&supervisor, summary(cpu: 111), 0...10)
        XCTAssertTrue(supervisor.isOverriding)
        XCTAssertNil(supervisor.backstop)
        feed(&supervisor, summary(cpu: 116), 11...21)
        XCTAssertNotNil(supervisor.backstop)
    }

    func testEveryChipsNumbersFitTogether() {
        for name in ["Apple M4 Pro", "Apple M4 Max", "unknown"] {
            let chip = ChipThermals.named(name)
            XCTAssertEqual(chip.standard.clamped(for: chip), chip.standard, name)
            XCTAssertLessThanOrEqual(chip.criticalRange.upperBound, chip.backstop, name)
            XCTAssertLessThanOrEqual(chip.sustainedRange.upperBound + OverheatProtection.minimumGap, chip.criticalRange.upperBound, name)
            let wild = OverheatProtection(enabled: true, sustainedCelsius: 900, criticalCelsius: .nan).clamped(for: chip)
            XCTAssertLessThanOrEqual(wild.criticalCelsius, chip.criticalRange.upperBound, name)
            XCTAssertGreaterThanOrEqual(wild.criticalCelsius, wild.sustainedCelsius + OverheatProtection.minimumGap, name)
        }
    }

    func testARequestIsClampedForTheChipItRunsOn() {
        var request = allFans(.curve(balancedCurve))
        request.protection = OverheatProtection(enabled: true, sustainedCelsius: 112, criticalCelsius: 115)
        for (chip, sustained) in [(ChipThermals.conservative, 105.0), (.named("Apple M4 Max"), 112.0)] {
            let bench = Bench(chip: chip)
            bench.apply(request)
            XCTAssertEqual(bench.status.fanRequest?.protection?.sustainedCelsius, sustained)
        }
    }

    // MARK: The last resort

    func testTheLastResortNeverSlowsAFanAtMaximum() {
        let bench = Bench()
        bench.apply(fans(.maximum, .curve(lazyCurve)))
        bench.run(5)
        bench.run(30, cpu: 111)
        XCTAssertNotNil(bench.status.fanRequest, "handing back would slow the fan at maximum")
        XCTAssertEqual(bench.target(0), Bench.maximum)
        XCTAssertEqual(bench.target(1), Bench.maximum, "the unlock is shared, so the other fan helps instead of going back")
        bench.run(20, cpu: 80)
        XCTAssertLessThan(bench.target(1), Bench.maximum, "and follows its curve again once it is cooler")
        XCTAssertEqual(bench.target(0), Bench.maximum)
    }

    func testTheLastResortHandsBackFansThatAreNotAtMaximum() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 50)))
        bench.run(30, cpu: 111)
        XCTAssertNil(bench.status.fanRequest)
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertTrue(bench.isLocked)
        XCTAssertNil(bench.status.supervisorReason, "nothing is controlled, so nothing is protected either")
    }

    func testANewRequestAfterHeatStartsAfresh() {
        let bench = Bench()
        bench.apply(allFans(.curve(lazyCurve)))
        bench.run(20, cpu: 105)
        XCTAssertNotNil(bench.status.supervisorReason)
        bench.apply(allFans(.system))
        XCTAssertNil(bench.status.supervisorReason)
        bench.inputs.cpu = 60
        bench.apply(allFans(.curve(lazyCurve)))
        XCTAssertNil(bench.status.supervisorReason, "the heat from before is not carried over")
    }
}
