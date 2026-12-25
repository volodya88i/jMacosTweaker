import Core
@testable import HelperCore
import Shared
import XCTest

/// Fans are only held while the cores that get hottest can be read.
final class CoverageTests: XCTestCase {
    func testAMacWithoutTheFastCoresIsRefusedAndNeverTouched() {
        let bench = Bench()
        bench.inputs.covers = false
        bench.apply(allFans(.curve(balancedCurve)))
        bench.run(10, cpu: 60)
        XCTAssertNil(bench.status.fanRequest)
        XCTAssertEqual(bench.core.lastError, "The temperature of this Mac's fastest CPU cores cannot be read, so fan control stays off.")
        XCTAssertTrue(bench.port.writes.isEmpty)
    }

    func testAGPUReadingDoesNotStandInForTheCPU() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(5)
        bench.inputs.cpu = nil
        bench.run(4)
        XCTAssertEqual(bench.mode(0), 1, "a short gap changes nothing")
        bench.run(3)
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertNil(bench.status.fanRequest)
        XCTAssertEqual(bench.core.lastError, "The CPU temperature could not be read, so fans went back to system control.")
    }

    func testMaximumNeedsNoCoverage() {
        let bench = Bench()
        bench.inputs.covers = false
        bench.apply(allFans(.maximum))
        bench.run(30)
        XCTAssertEqual(bench.target(0), Bench.maximum)
        XCTAssertNotNil(bench.status.fanRequest)
    }

    func testFromMaximumToACurveWithoutCoverageHandsBack() {
        let bench = Bench()
        bench.inputs.covers = false
        bench.apply(allFans(.maximum))
        bench.run(30)
        bench.apply(allFans(.curve(balancedCurve)))
        bench.run(6)
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertNil(bench.status.fanRequest)
    }

    func testAtTheBottomOfTheCurveAGapCostsNothing() {
        let bench = Bench()
        bench.inputs.cpu = 35
        bench.apply(allFans(.curve(balancedCurve)))
        bench.run(5)
        XCTAssertNotNil(bench.status.autoUntil)
        bench.inputs.covers = false
        bench.run(60)
        XCTAssertNotNil(bench.status.fanRequest, "macOS has the fans, so there is nothing to protect")
        bench.inputs.covers = true
        bench.run(20, cpu: 70)
        XCTAssertEqual(bench.mode(0), 1)
    }

    func testAHandBackGoesOnWhileNothingCanBeRead() {
        let bench = Bench()
        bench.apply(allFans(.curve(balancedCurve)))
        bench.run(5, cpu: 70)
        XCTAssertEqual(bench.mode(0), 1)
        bench.port.rejectKeys = [FanKeys.mode(0)]
        bench.run(66, cpu: 30)
        XCTAssertNotNil(bench.status.autoUntil)
        XCTAssertEqual(bench.mode(0), 1, "refused so far")
        bench.inputs.covers = false
        bench.port.rejectKeys = []
        bench.run(2)
        XCTAssertNotEqual(bench.mode(0), 1)
    }

    func testAnEmptyGPUMeansCoolAndNotLost() {
        for sensor in [ControlSensor.gpu, .custom(ids: ["smc:Tg0D"], useAverage: true)] {
            let bench = Bench()
            bench.inputs.custom = [SensorReading(id: .smc("Tg0D"), value: 60)]
            bench.inputs.gpu = 60
            bench.apply(FanRequest(policies: [0: .curve(balancedCurve), 1: .curve(balancedCurve)], sensor: sensor))
            bench.run(10, cpu: 60)
            bench.inputs.custom = []
            bench.inputs.gpu = nil
            bench.run(30)
            XCTAssertNotNil(bench.status.fanRequest, "\(sensor)")
            XCTAssertEqual(bench.mode(0), 1)
        }
    }

    func testALostSensorOfAnotherKindStillEndsControl() {
        for sensor in [ControlSensor.ssd, .custom(ids: ["smc:TH0x"], useAverage: false)] {
            let bench = Bench()
            bench.inputs.groups = [.smc("TH0x"): .ssd]
            bench.inputs.custom = [SensorReading(id: .smc("TH0x"), value: 60)]
            bench.inputs.ssd = 60
            bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), sensor: sensor))
            bench.run(10)
            bench.inputs.custom = []
            bench.inputs.ssd = nil
            bench.run(6)
            XCTAssertNil(bench.status.fanRequest, "\(sensor)")
            XCTAssertEqual(bench.mode(0), 3)
        }
    }

    /// Cores that are powered down say no more than "40 °C or cooler".
    func testCoresThatPowerDownAreCoolAndNotLost() {
        for sensor in [ControlSensor.cpuHottest, .cpuAverage, .hottest, .gpu] {
            let bench = Bench()
            bench.inputs.covers = true
            bench.inputs.gpu = nil
            bench.apply(fans(.curve(lazyCurve), .constant(percent: 0), sensor: sensor))
            bench.run(40, cpu: 101)
            XCTAssertGreaterThan(bench.target(1), Bench.minimum + 500)
            XCTAssertNotNil(bench.status.supervisorReason)
            bench.inputs.cpu = nil
            bench.inputs.ssd = nil
            bench.inputs.batteryTemperature = nil
            bench.run(40)
            XCTAssertNotNil(bench.status.fanRequest, "\(sensor)")
            XCTAssertNil(bench.status.supervisorReason, "\(sensor)")
            XCTAssertEqual(bench.target(1), Bench.minimum, "the floor does not stay where the heat was")
        }
    }

    /// The last good value stands in for a missing one, and it is the filtered value, not the raw one.
    func testAShortGapHoldsTheFilteredTemperature() {
        let bench = Bench()
        bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), sensor: .ssd, response: .fast))
        bench.inputs.ssd = 70
        bench.run(40)
        let settled = bench.target(0)
        XCTAssertGreaterThan(settled, Bench.rpm(60))
        bench.inputs.ssd = 80
        bench.run(1)
        bench.inputs.ssd = nil
        bench.run(4)
        XCTAssertEqual(bench.target(0), settled, accuracy: 60)
    }

    func testAnotherSensorDoesNotStartFromTheOldOnesTemperature() {
        let bench = Bench()
        bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), sensor: .cpuHottest))
        bench.run(20, cpu: 75)
        bench.inputs.ssd = nil
        bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), sensor: .ssd))
        let before = bench.target(0)
        bench.run(4)
        XCTAssertLessThanOrEqual(bench.target(0), max(before, Bench.rpm(CurveMath.floorPercent(at: 75))) + 1, "the CPU's 75 °C is not the SSD's")
    }
}

/// No request is ever weaker than macOS.
final class FloorTests: XCTestCase {
    private func floorSpeed(_ temperature: Double) -> Double { Bench.rpm(CurveMath.floorPercent(at: temperature)) }

    func testTheFloorHoldsWithEveryResponse() {
        for response in FanResponse.allCases {
            let bench = Bench()
            bench.apply(fans(.curve(lazyCurve), .curve(lazyCurve), response: response))
            var second = 0
            // Hot, with a one-second dip now and then. A filter that takes the lowest value never saw anything but the dips.
            bench.run(60) {
                second += 1
                bench.inputs.cpu = second % 6 == 0 ? 60 : 95
            }
            XCTAssertGreaterThanOrEqual(bench.target(0), floorSpeed(95) - 1, "\(response)")
        }
    }

    func testTheFloorIsNotHeldUpByACalmResponse() {
        let bench = Bench()
        bench.apply(fans(.curve(lazyCurve), .curve(lazyCurve), response: .calm))
        bench.run(10, cpu: 60)
        bench.run(14, cpu: 99)
        XCTAssertGreaterThanOrEqual(bench.target(0), floorSpeed(99) - 1)
    }

    func testAShortSpikeDoesNotMoveTheFloor() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 0)))
        bench.run(20, cpu: 70)
        bench.run(4, cpu: 99)
        bench.run(10, cpu: 70)
        XCTAssertEqual(bench.target(0), Bench.minimum)
        XCTAssertFalse(bench.port.writes.contains { $0.key == FanKeys.target(0) && $0.value > Bench.minimum + 1 })
    }

    func testTheFloorStaysThroughAGap() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 0)))
        bench.run(40, cpu: 95)
        let floor = bench.target(0)
        XCTAssertGreaterThan(floor, Bench.minimum + 100)
        bench.inputs.cpu = nil
        bench.run(4)
        XCTAssertEqual(bench.target(0), floor)
    }

    // MARK: One fan on Auto

    func testAFanOnAutoGetsTheFloorWhileTheUnlockIsOn() {
        let bench = Bench()
        bench.apply(fans(.constant(percent: 0), .system))
        bench.run(5, cpu: 50)
        XCTAssertEqual(bench.mode(1), 1, "macOS does not control it with the unlock on")
        XCTAssertEqual(bench.target(1), Bench.minimum)
        bench.run(40, cpu: 98)
        XCTAssertGreaterThanOrEqual(bench.target(1), floorSpeed(98) - 1)
        bench.apply(allFans(.system))
        bench.run(1)
        XCTAssertEqual(bench.mode(1), 3)
        XCTAssertTrue(bench.isLocked)
    }

    func testAFanOnAutoStaysWithMacOSWhereThereIsNoUnlock() {
        let bench = Bench(port: MockPort(mode: 0, withUnlock: false))
        bench.apply(fans(.constant(percent: 40), .system))
        bench.run(5)
        XCTAssertEqual(bench.mode(0), 1)
        XCTAssertEqual(bench.mode(1), 0)
        XCTAssertFalse(bench.port.writes.contains { $0.key == FanKeys.mode(1) })
    }

    func testAFanSwitchedToAutoGoesBackEvenIfRefusedAtFirst() {
        let bench = Bench(port: MockPort(mode: 0, withUnlock: false))
        bench.apply(allFans(.constant(percent: 40)))
        bench.run(5)
        bench.port.rejectKeys = [FanKeys.mode(1)]
        bench.apply(fans(.constant(percent: 40), .system))
        bench.run(3)
        XCTAssertEqual(bench.mode(1), 1)
        bench.port.rejectKeys = []
        bench.run(1)
        XCTAssertEqual(bench.mode(1), 0)
        XCTAssertEqual(bench.mode(0), 1)
        let saved = bench.journal.load(RestoreJournal.self)
        XCTAssertNotNil(saved?.originalFanModes[0])
    }
}
