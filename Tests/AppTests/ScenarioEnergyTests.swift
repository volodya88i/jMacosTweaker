import Core
import Shared
import XCTest

/// The energy mode a scenario sets belongs to macOS, so it has to arrive, and it has to go back.
@MainActor
final class ScenarioEnergyTests: XCTestCase {
    /// A scenario that holds on any Mac, whatever its power source.
    private func bench(_ mode: EnergyMode = .lowPower) -> TestBench {
        TestBench {
            var scenario = Scenario(name: "Always")
            scenario.when.hours = ScenarioHours(start: 0, end: 0)
            scenario.then.energy = mode
            $0.stored.scenarios = [scenario]
        }
    }

    func testARefusedEnergyModeIsTriedAgainAndItsErrorStays() async {
        let bench = bench()
        bench.helper.refusesEnergy = true
        bench.scenarios.start()
        bench.control.start()
        let failed = await bench.wait { bench.scenarios.energyError != nil }
        XCTAssertTrue(failed)
        // The app was started again, and macOS accepts it now. The first copy stays refused: it is still alive here, and
        // would otherwise set the mode itself before the second one can.
        let second = TestBench(bench.defaults)
        second.scenarios.start()
        second.control.start()
        let applied = await second.wait { second.helper.energy[.adapter] == .lowPower }
        XCTAssertTrue(applied, "the record of the first try stood in the way")
    }

    func testAFailedChoiceByHandDoesNotEndTheScenarios() async {
        let bench = bench()
        bench.scenarios.start()
        bench.control.start()
        let applied = await bench.wait { bench.helper.energy[.adapter] == .lowPower }
        XCTAssertTrue(applied)
        bench.helper.refusesEnergy = true
        bench.tweaks.setEnergy(.highPower, for: .adapter)
        _ = await bench.wait { bench.tweaks.energyError != nil }
        await bench.settle()
        XCTAssertEqual(bench.scenarios.outcome.energy?.value, .lowPower)
    }

    func testChoosingTheSensorByHandEndsTheScenariosFans() {
        let bench = TestBench {
            var scenario = Scenario(name: "Always")
            scenario.when.hours = ScenarioHours(start: 0, end: 0)
            scenario.then.fan = .maximum
            $0.stored.scenarios = [scenario]
        }
        bench.scenarios.start()
        XCTAssertNotNil(bench.scenarios.outcome.fan)
        bench.control.setSensor(.gpu)
        XCTAssertNil(bench.scenarios.outcome.fan)
    }

    func testARefusedEnergyModeIsTriedAgainInTheSameRun() async {
        let bench = bench()
        bench.helper.refusesEnergy = true
        bench.scenarios.start()
        bench.control.start()
        _ = await bench.wait { bench.scenarios.energyError != nil }
        await bench.settle()
        XCTAssertNotNil(bench.scenarios.energyError, "it stays until it worked")
        bench.helper.refusesEnergy = false
        let applied = await bench.wait(8) { bench.helper.energy[.adapter] == .lowPower && bench.helper.energy[.battery] == .lowPower }
        XCTAssertTrue(applied)
        let cleared = await bench.wait { bench.scenarios.energyError == nil }
        XCTAssertTrue(cleared)
    }

    func testAModeTheOwnerChangedElsewhereStays() async {
        let bench = bench()
        bench.scenarios.start()
        bench.control.start()
        _ = await bench.wait { bench.helper.energy == [.adapter: .lowPower, .battery: .lowPower] }
        await bench.settle()
        bench.helper.energy[.adapter] = .highPower
        for _ in 0..<2 {
            bench.control.sync()
            await bench.control.refresh()
            await bench.settle()
        }
        XCTAssertEqual(bench.helper.energy[.adapter], .highPower)
    }

    // MARK: Removing the helper

    func testRemovingTheHelperPutsTheEnergyModeBackFirst() async {
        let bench = bench()
        bench.scenarios.start()
        bench.control.start()
        _ = await bench.wait { bench.helper.energy == [.adapter: .lowPower, .battery: .lowPower] }
        await bench.settle()
        var atRemoval: [PowerSource: EnergyMode] = [:]
        bench.control.uninstall = { [helper = bench.helper] _ in
            atRemoval = helper.energy
            return true
        }
        bench.control.removeHelper()
        _ = await bench.wait { !atRemoval.isEmpty }
        XCTAssertEqual(atRemoval, [.adapter: .automatic, .battery: .automatic])
        await bench.settle()
        XCTAssertFalse(bench.control.energyStayedChanged)
    }

    func testCancellingTheRemovalGivesTheScenarioItsModeBack() async {
        let bench = bench()
        bench.scenarios.start()
        bench.control.start()
        _ = await bench.wait { bench.helper.energy[.adapter] == .lowPower }
        await bench.settle()
        bench.control.removeHelper()
        _ = await bench.wait { bench.helper.energy[.adapter] == .automatic }
        let again = await bench.wait { bench.helper.energy == [.adapter: .lowPower, .battery: .lowPower] }
        XCTAssertTrue(again)
    }

    func testAModeThatCouldNotBePutBackIsSaid() async {
        let bench = bench()
        bench.scenarios.start()
        bench.control.start()
        _ = await bench.wait { bench.helper.energy == [.adapter: .lowPower, .battery: .lowPower] }
        await bench.settle()
        bench.helper.refusesEnergy = true
        bench.control.uninstall = { _ in true }
        bench.control.removeHelper()
        let said = await bench.wait { bench.control.energyStayedChanged }
        XCTAssertTrue(said)
    }
}
