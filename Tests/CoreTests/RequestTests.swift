import Shared
import XCTest
@testable import Core

/// When a request goes out again by itself, and when it must not.
final class RequestTests: XCTestCase {
    func testAnAnswerCountsUntilSomethingElseIsWanted() {
        var gate = RequestGate<Int>()
        XCTAssertTrue(gate.take(1, isHeld: false))
        gate.finish(1, answered: true)
        XCTAssertFalse(gate.take(1, isHeld: false), "refused, or handed back by the helper itself")
        XCTAssertTrue(gate.take(2, isHeld: false))
    }

    func testTheOwnerCanAskForTheSameThingAgain() {
        var gate = RequestGate<Int>()
        gate.finish(1, answered: true)
        gate.ask()
        XCTAssertTrue(gate.take(1, isHeld: true))
        XCTAssertFalse(gate.take(1, isHeld: true), "once")
    }

    func testARequestWithoutAnAnswerWaitsForARetry() {
        var gate = RequestGate<Int>()
        XCTAssertTrue(gate.take(1, isHeld: false))
        gate.finish(1, answered: false)
        XCTAssertFalse(gate.take(1, isHeld: false))
        XCTAssertTrue(gate.isOpen(1, isHeld: false))
        XCTAssertTrue(gate.take(2, isHeld: false), "something else can go out at once")
        gate.finish(2, answered: false)
        gate.retry()
        XCTAssertTrue(gate.take(2, isHeld: false))
    }

    func testANewHelperIsAskedAgainAndAHopelessOneIsNot() {
        var gate = RequestGate<Int>()
        gate.finish(1, answered: true)
        gate.forget()
        XCTAssertTrue(gate.take(1, isHeld: false))
        gate.finish(1, answered: false)
        gate.giveUp(on: 1)
        gate.retry()
        XCTAssertFalse(gate.isOpen(1, isHeld: false))
    }

    func testNothingIsSentForWhatTheHelperDoesAnyway() {
        var gate = RequestGate<Int>()
        XCTAssertFalse(gate.take(0, isHeld: true))
    }

    func testAnOldAnswerIsVoidOnceSomethingElseWasInEffect() {
        var gate = RequestGate<Int>()
        gate.finish(1, answered: true)
        XCTAssertFalse(gate.take(0, isHeld: true), "the helper does this anyway")
        XCTAssertTrue(gate.take(1, isHeld: false), "wanted anew, not still")
    }

    func testANumberedNameDoesNotPushAsideACurveThatHadItFirst() {
        let curve = FanPreset.silent.curve!
        let sensors: [ControlSensor] = [.gpu, .ssd, .hottest]
        let presets = zip(["Quiet", "Quiet", "Quiet 2"], sensors).map { NamedPreset(name: $0, curve: curve, sensor: $1) }
        XCTAssertEqual(NamedPreset.withUniqueNames(presets).map(\.name), ["Quiet", "Quiet 3", "Quiet 2"])
    }

    // MARK: Energy

    func testAnEnergyModeThatDidNotArriveIsAskedForAgain() {
        let first = EnergyPlan(wanted: .lowPower, record: nil, current: [.adapter: .automatic])
        let second = EnergyPlan(wanted: .lowPower, record: first.record, current: [.adapter: .automatic])
        XCTAssertEqual(second.requests, first.requests)
        XCTAssertEqual(second.record?.originals, [.adapter: .automatic])
    }

    func testOnlyTheSourceThatFailedIsAskedForAgain() {
        // The adapter's arrived, and the owner has changed it since. The battery's never did.
        let record = EnergyRecord(applied: .lowPower, originals: [.adapter: .automatic, .battery: .automatic], confirmed: [.adapter])
        let plan = EnergyPlan(wanted: .lowPower, record: record, current: [.adapter: .highPower, .battery: .automatic])
        XCTAssertEqual(plan.requests, [EnergyRequest(source: .battery, mode: .lowPower)])
    }

    func testAnAnswerThatWasLostIsNotTakenForTheOwnersMode() {
        let record = EnergyRecord(applied: .lowPower, originals: [.adapter: .automatic], confirmed: [])
        let plan = EnergyPlan(wanted: .lowPower, record: record, current: [.adapter: .lowPower])
        XCTAssertEqual(plan.requests, [])
        XCTAssertEqual(plan.record, EnergyRecord(applied: .lowPower, originals: [.adapter: .automatic]))
    }

    func testARecordFromAnEarlierVersionStillLoads() throws {
        let old = Data(#"{"applied":1,"originals":["adapter",0]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(EnergyRecord.self, from: old).confirmed, [.adapter])
    }

    // MARK: Pausing

    func testOnlyLevelsBelowTheBatterysAreOfferedForAPause() {
        XCTAssertEqual(ChargeStateMachine.pauseLevels(below: 62), 20...60)
        XCTAssertEqual(ChargeStateMachine.pauseLevels(below: 60), 20...55)
        XCTAssertEqual(ChargeStateMachine.pauseLevels(below: 100), 20...95)
        XCTAssertEqual(ChargeStateMachine.pauseLevels(below: 21), 20...20)
        XCTAssertNil(ChargeStateMachine.pauseLevels(below: 20))
    }
}
