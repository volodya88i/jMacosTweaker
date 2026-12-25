import Foundation
import Shared
import XCTest
@testable import Core

final class ScenarioTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// 2026-12-23 is a Wednesday, weekday 4.
    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func scenario(_ name: String, _ change: (inout Scenario) -> Void) -> Scenario {
        var result = Scenario(name: name)
        change(&result)
        return result
    }

    private let editor = ScenarioApp(id: "com.example.editor", name: "Editor")

    // MARK: Conditions

    func testNoConditionNeverHolds() {
        XCTAssertFalse(ScenarioConditions().hold(in: ScenarioState()))
    }

    func testAppOpenAndInFront() {
        var when = ScenarioConditions()
        when.apps = [editor, ScenarioApp(id: "other", name: "Other")]
        XCTAssertFalse(when.hold(in: ScenarioState(openApps: ["x"])))
        XCTAssertTrue(when.hold(in: ScenarioState(openApps: ["x", editor.id], frontApp: "x")), "one of the apps is enough")
        when.inFront = true
        XCTAssertFalse(when.hold(in: ScenarioState(openApps: [editor.id], frontApp: "x")))
        XCTAssertFalse(when.hold(in: ScenarioState(openApps: [editor.id], frontApp: nil)))
        XCTAssertTrue(when.hold(in: ScenarioState(openApps: [editor.id], frontApp: editor.id)))
    }

    func testAllConditionsMustHold() {
        var when = ScenarioConditions()
        when.apps = [editor]
        when.power = .adapter
        when.externalDisplay = true
        XCTAssertTrue(when.hold(in: ScenarioState(openApps: [editor.id], power: .adapter, hasExternalDisplay: true)))
        XCTAssertFalse(when.hold(in: ScenarioState(openApps: [editor.id], power: .battery, hasExternalDisplay: true)))
        XCTAssertFalse(when.hold(in: ScenarioState(openApps: [editor.id], power: .adapter, hasExternalDisplay: false)))
        when.externalDisplay = false
        XCTAssertTrue(when.hold(in: ScenarioState(openApps: [editor.id], power: .adapter, hasExternalDisplay: false)))
    }

    // MARK: Hours

    func testHoursWithinADay() {
        let hours = ScenarioHours(start: 9 * 60, end: 18 * 60, days: [4])
        XCTAssertFalse(hours.contains(date(23, 8, 59), calendar: calendar))
        XCTAssertTrue(hours.contains(date(23, 9), calendar: calendar))
        XCTAssertTrue(hours.contains(date(23, 17, 59), calendar: calendar))
        XCTAssertFalse(hours.contains(date(23, 18), calendar: calendar))
        XCTAssertFalse(hours.contains(date(24, 12), calendar: calendar), "Thursday is not chosen")
    }

    func testHoursOverMidnightBelongToTheDayTheyBegan() {
        let hours = ScenarioHours(start: 22 * 60, end: 7 * 60, days: [4])
        XCTAssertFalse(hours.contains(date(23, 6), calendar: calendar), "that night began on Tuesday")
        XCTAssertTrue(hours.contains(date(23, 23), calendar: calendar))
        XCTAssertTrue(hours.contains(date(24, 6, 59), calendar: calendar))
        XCTAssertFalse(hours.contains(date(24, 7), calendar: calendar))
        XCTAssertFalse(hours.contains(date(24, 23), calendar: calendar))
    }

    func testSaturdayNightRunsIntoSunday() {
        let hours = ScenarioHours(start: 22 * 60, end: 7 * 60, days: [7])
        XCTAssertTrue(hours.contains(date(27, 3), calendar: calendar))
    }

    func testEqualStartAndEndIsAWholeDay() {
        let hours = ScenarioHours(start: 480, end: 480)
        for hour in 0..<24 { XCTAssertTrue(hours.contains(date(23, hour), calendar: calendar)) }
    }

    func testNextChange() {
        let hours = ScenarioHours(start: 22 * 60, end: 7 * 60)
        XCTAssertEqual(hours.nextChange(after: date(23, 12), calendar: calendar), date(23, 22))
        XCTAssertEqual(hours.nextChange(after: date(23, 22), calendar: calendar), date(24, 7))
        // 02:30 does not exist on the night the clocks go forward. There still has to be a next change.
        let gap = ScenarioHours(start: 150, end: 200)
        let next = gap.nextChange(after: date(29, 1, month: 3), calendar: calendar)
        XCTAssertEqual(next, date(29, 3, month: 3))
    }

    // MARK: Outcome

    func testFirstInTheListDecidesEachSettingByItself() {
        let quiet = scenario("Quiet") { $0.then.fan = .auto }
        let render = scenario("Render") { $0.then.fan = .maximum; $0.then.awake = .system }
        let outcome = ScenarioOutcome(active: [quiet, render], takenOver: [:])
        XCTAssertEqual(outcome.fan?.value, .auto)
        XCTAssertEqual(outcome.fan?.scenario, quiet.id)
        XCTAssertEqual(outcome.awake?.scenario, render.id)
        XCTAssertNil(outcome.energy)
    }

    func testAChoiceByHandWinsUntilTheScenarioChanges() {
        let quiet = scenario("Quiet") { $0.then.fan = .auto }
        let render = scenario("Render") { $0.then.fan = .maximum; $0.then.awake = .system }
        let taken: [ScenarioSetting: UUID] = [.fans: render.id]
        let alone = ScenarioOutcome(active: [render], takenOver: taken)
        XCTAssertNil(alone.fan)
        XCTAssertNotNil(alone.awake, "only the setting that was changed is given up")
        XCTAssertNil(ScenarioOutcome(active: [render, quiet], takenOver: taken).fan, "the next one in line does not step in")
        XCTAssertEqual(ScenarioOutcome(active: [quiet, render], takenOver: taken).fan?.value, .auto, "one further up does")
    }

    func testOnlyCompleteScenariosThatAreOnRun() {
        let state = ScenarioState(power: .battery)
        var item = scenario("Battery") { $0.when.power = .battery }
        XCTAssertTrue(ScenarioRules.active([item], in: state).isEmpty, "nothing to do")
        item.then.energy = .lowPower
        XCTAssertEqual(ScenarioRules.active([item], in: state).count, 1)
        item.isOn = false
        XCTAssertTrue(ScenarioRules.active([item], in: state).isEmpty)
    }

    func testEndingWaitsLongerThanStarting() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(ScenarioRules.delay(from: [], to: [a]), 2)
        XCTAssertEqual(ScenarioRules.delay(from: [a], to: []), 10)
        XCTAssertEqual(ScenarioRules.delay(from: [a], to: [b]), 2)
    }

    // MARK: Storage

    func testRoundTripAndBadEntries() throws {
        let item = scenario("All") {
            $0.when.apps = [editor]
            $0.when.hours = ScenarioHours(start: 60, end: 120, days: [1, 7])
            $0.then.fan = .curve(name: "Studio")
            $0.then.energy = .highPower
        }
        let data = try JSONEncoder().encode([item])
        XCTAssertEqual(try JSONDecoder().decode([Scenario].self, from: data), [item])
        let mixed = Data("[{\"name\":\"from the future\"},".utf8) + data.dropFirst()
        XCTAssertEqual(try JSONDecoder().decode([Lenient<Scenario>].self, from: mixed).compactMap(\.value), [item])
    }

    func testNormalizing() {
        let item = scenario("Bad") {
            $0.when.hours = ScenarioHours(start: -5, end: 9000, days: [0, 3, 12])
            $0.then.fan = .fixed(percent: 400)
        }
        let result = ScenarioRules.normalized([item, item])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].when.hours, ScenarioHours(start: 0, end: 1439, days: [3]))
        XCTAssertEqual(result[0].then.fan, .fixed(percent: 100))
    }

    // MARK: Energy

    func testEnergyThereAndBack() {
        let before: [PowerSource: EnergyMode] = [.adapter: .automatic, .battery: .lowPower]
        let start = EnergyPlan(wanted: .lowPower, record: nil, current: before)
        XCTAssertEqual(start.requests, [EnergyRequest(source: .adapter, mode: .lowPower)])
        XCTAssertEqual(start.record, EnergyRecord(applied: .lowPower, originals: before, confirmed: [.battery]), "the adapter's is only asked for")
        let end = EnergyPlan(wanted: nil, record: start.record, current: [.adapter: .lowPower, .battery: .lowPower])
        XCTAssertEqual(end.requests, [EnergyRequest(source: .adapter, mode: .automatic)])
        XCTAssertNil(end.record)
    }

    func testEnergyFromOneScenarioToAnotherKeepsTheFirstOriginal() {
        let record = EnergyRecord(applied: .lowPower, originals: [.adapter: .automatic])
        let next = EnergyPlan(wanted: .highPower, record: record, current: [.adapter: .lowPower])
        XCTAssertEqual(next.requests, [EnergyRequest(source: .adapter, mode: .highPower)])
        XCTAssertEqual(next.record?.originals, [.adapter: .automatic])
    }

    func testEnergyChangedByTheOwnerMeanwhileStays() {
        let record = EnergyRecord(applied: .lowPower, originals: [.adapter: .automatic, .battery: .automatic])
        let current: [PowerSource: EnergyMode] = [.adapter: .highPower, .battery: .lowPower]
        XCTAssertEqual(EnergyPlan(wanted: .lowPower, record: record, current: current).requests, [])
        XCTAssertEqual(EnergyPlan(wanted: nil, record: record, current: current).requests, [EnergyRequest(source: .battery, mode: .automatic)])
    }

    func testEnergyWithNothingToDo() {
        let plan = EnergyPlan(wanted: nil, record: nil, current: [.adapter: .automatic])
        XCTAssertEqual(plan.requests, [])
        XCTAssertNil(plan.record)
    }
}
