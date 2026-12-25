@testable import Core
import Shared
import XCTest

final class FloorFilterTests: XCTestCase {
    private func feed(_ filter: inout FloorFilter, _ values: [Double?], from start: Int = 0) -> Double? {
        var last: Double?
        for (offset, value) in values.enumerated() { last = filter.add(value, now: TimeInterval(start + offset)) }
        return last
    }

    func testFollowsHeatThatLasts() {
        var filter = FloorFilter()
        XCTAssertEqual(feed(&filter, Array(repeating: 60, count: 20)), 60)
        XCTAssertEqual(feed(&filter, Array(repeating: 95, count: 5), from: 20), 60)
        XCTAssertEqual(feed(&filter, Array(repeating: 95, count: 4), from: 25), 95)
    }

    func testDipsAndGapsChangeNothing() {
        var filter = FloorFilter()
        _ = feed(&filter, Array(repeating: 95, count: 20))
        XCTAssertEqual(feed(&filter, [60, 95, 60, nil, nil], from: 20), 95)
    }

    func testFallsOnlyWhenItIsReallyCooler() {
        var filter = FloorFilter()
        _ = feed(&filter, Array(repeating: 90, count: 20))
        XCTAssertEqual(feed(&filter, Array(repeating: 88.5, count: 20), from: 20), 90)
        XCTAssertEqual(feed(&filter, Array(repeating: 87, count: 20), from: 40), 87)
    }

    func testKnowsNothingBeforeTheFirstReading() {
        var filter = FloorFilter()
        XCTAssertNil(filter.add(nil, now: 0))
        XCTAssertEqual(filter.add(80, now: 1), 80)
    }
}

final class FanRampTests: XCTestCase {
    private func run(_ ramp: inout FanRamp, temperature: Double, seconds: ClosedRange<Int>) -> Double? {
        var last: Double?
        for second in seconds {
            last = ramp.step(temperature: temperature, now: TimeInterval(second)) { ($0 - 40) * 100 } ?? last
        }
        return last
    }

    func testCarriesOnFromTheSpeedTheFanHas() {
        var ramp = FanRamp(tuning: .init(), from: 3000, now: 0)
        let next = run(&ramp, temperature: 90, seconds: 0...1)
        XCTAssertLessThanOrEqual(next ?? 3000, 3000 + FanRamp.Tuning().rampUpPerSecond)
    }

    /// Slowing down is four times gentler than speeding up, so a short pause in the work is not heard.
    func testSlowsDownGently() {
        let tuning = FanRamp.Tuning()
        XCTAssertEqual(tuning.rampDownPerSecond, 150)
        var ramp = FanRamp(tuning: tuning, from: 5000, now: 0)
        _ = run(&ramp, temperature: 90, seconds: 0...20)
        var speeds: [Double] = []
        for second in 21...50 {
            if let speed = ramp.step(temperature: 50, now: TimeInterval(second), target: { ($0 - 40) * 100 }) { speeds.append(speed) }
        }
        XCTAssertGreaterThan(speeds.count, 3)
        for (before, after) in zip(speeds, speeds.dropFirst()) { XCTAssertLessThanOrEqual(before - after, 151) }
    }
}

final class FanReaderTests: XCTestCase {
    private struct FakeSMC: SMCReading {
        var numbers: [String: Double]
        func keyCount() throws(SMCError) -> Int { numbers.count }
        func key(at index: Int) throws(SMCError) -> SMCKey { throw SMCError.keyNotFound("") }
        func info(for key: SMCKey) throws(SMCError) -> SMCKeyInfo {
            guard numbers[key.description] != nil else { throw SMCError.keyNotFound(key.description) }
            return SMCKeyInfo(size: 4, type: "flt ", attributes: 0xD0)
        }
        func read(_ key: SMCKey) throws(SMCError) -> SMCRawValue {
            guard let value = numbers[key.description] else { throw SMCError.keyNotFound(key.description) }
            return SMCRawValue(info: SMCKeyInfo(size: 4, type: "flt ", attributes: 0xD0), bytes: withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { Array($0) })
        }
    }

    func testOneFanWithoutLimitsDoesNotHideTheNext() {
        let reader = FanReader(smc: FakeSMC(numbers: [
            "FNum": 3, "F0Mn": 2000, "F0Mx": 7000, "F0Ac": 2500, "F0Md": 3, "F1Ac": 2500, "F2Mn": 1000, "F2Mx": 5000, "F2Ac": 1500, "F2md": 1
        ]))
        XCTAssertEqual(reader.reportedCount, 3)
        XCTAssertEqual(reader.fanCount, 2)
        let fans = reader.sample()
        XCTAssertEqual(fans.map(\.index), [0, 2])
        XCTAssertEqual(fans.map(\.actualRPM), [2500, 1500])
        XCTAssertEqual(fans.map(\.mode), [3, 1], "either spelling of the mode key")
    }
}

final class KnownToolsTests: XCTestCase {
    private func running(_ processes: Set<String>, installed: Set<String> = []) -> [ToolConflict] {
        ConflictDetector.detect(isInstalled: { installed.contains($0) }, isRunning: { processes.contains($0) })
    }

    func testToolsThatDriveFansOrChargingBlockOnlyThat() {
        for (process, name, area) in [
            ("com.tunabellysoftware.TGFanHelper", "TG Pro", ControlArea.fans), ("com.vorssaint.utils.fan-control", "Vorssaint", .fans),
            ("com.crystalidea.macsfancontrol.smcwrite", "Macs Fan Control", .fans), ("batt", "batt", .charging), ("BatFiHelper", "BatFi", .charging),
            ("me.mhaeuser.BatteryToolkit", "Battery Toolkit", .charging), ("com.apphousekitchen.aldente-pro.helper", "AlDente", .charging)
        ] {
            let conflicts = running([process])
            XCTAssertEqual(ConflictDetector.blocker(in: conflicts, area: area)?.name, name)
            XCTAssertNil(ConflictDetector.blocker(in: conflicts, area: area == .fans ? .charging : .fans), name)
            XCTAssertEqual(conflicts.compactMap(\.notice), [], name)
        }
    }

    func testMonitorsWithAHelperThatAlwaysRunsGetANoticeOnly() {
        for process in ["eu.exelban.Stats.SMC.Helper", "com.bjango.istatmenus.fans", "org.cindori.SenseiHelper"] {
            let conflicts = running([process])
            XCTAssertNil(ConflictDetector.blocker(in: conflicts, area: .fans), process)
            XCTAssertEqual(conflicts.count, 1, process)
            XCTAssertNotNil(conflicts.first?.notice, process)
        }
        XCTAssertEqual(
            running(["eu.exelban.Stats.SMC.Helper"]).first?.notice, "Stats can control the fans too. Use only one app for that at a time."
        )
    }

    func testAnInstalledToolIsFoundByAnyOfItsLabels() {
        let conflicts = running([], installed: ["org.cindori.SenseiTool", "cc.chlc.batt"])
        XCTAssertEqual(conflicts.map(\.tool.name), ["Sensei", "batt"])
        XCTAssertEqual(conflicts.filter(\.isRunning).count, 0)
        XCTAssertNil(ConflictDetector.blocker(in: conflicts, area: .charging))
    }

    func testOnlyProgramsOfRootCount() {
        let names = ConflictDetector.rootProcessNames()
        XCTAssertTrue(names.contains("launchd"))
        XCTAssertFalse(names.contains(ProcessInfo.processInfo.processName), "this test runs as a user")
    }
}

final class UnsteadyBatteryTests: XCTestCase {
    func testChargingStaysAllowedUntilReadingsAreGoodAgain() {
        var machine = ChargeStateMachine()
        let request = ChargeRequest(enabled: true, limit: 80, sailing: 5, heatProtection: false, heatLimit: 40, dischargeToLimit: false, topUp: false)
        func update(_ percent: Int?, _ uptime: TimeInterval) -> ChargeAction {
            machine.update(request: request, inputs: ChargeInputs(percent: percent, temperature: 25, externalConnected: true), uptime: uptime)
        }
        XCTAssertEqual(update(90, 0), .inhibitCharging)
        XCTAssertEqual(update(nil, 1), .allowCharging, "at once")
        XCTAssertEqual(update(90, 2), .allowCharging)
        XCTAssertEqual(update(90, 60), .allowCharging)
        XCTAssertEqual(update(90, 61), .inhibitCharging)
    }
}
