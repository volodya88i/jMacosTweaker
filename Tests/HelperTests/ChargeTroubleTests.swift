import Core
@testable import HelperCore
import Shared
import XCTest

/// Charging that does not do what was asked, and pauses that must not outlive their time.
final class ChargeTroubleTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private let port = MockPort()
    private let inputs = MockInputs()
    private let store = MemoryStore()
    private let clock = Clock()
    private lazy var core = makeCore(port: port, inputs: inputs, charge: store, wallClock: { [clock] in clock.now })

    override func setUp() {
        inputs.percent = 80
        inputs.isCharging = false
    }

    private var inhibit: Double? { port.value(KeyWhitelist.chargeInhibit) }
    private var inhibitWrites: Int { port.writes.filter { $0.key == KeyWhitelist.chargeInhibit && $0.value == 1 }.count }

    private func pause(minutes: Double) -> ChargeRequest {
        var request = ChargeRequest.off
        request.pause = ChargePause(until: clock.now.addingTimeInterval(minutes * 60), untilPercent: nil)
        return request
    }

    private let limit = ChargeRequest(
        enabled: true, limit: 70, sailing: 5, heatProtection: false, heatLimit: 40, dischargeToLimit: false, topUp: false
    )

    /// Uptime and the time of day move together, unless a test moves one alone.
    private func run(_ seconds: ClosedRange<Int>) {
        for second in seconds {
            clock.now += 1
            core.tick(now: TimeInterval(second))
        }
    }

    func testAPauseThatHasNoEffectIsOver() {
        inputs.isCharging = true
        let request = pause(minutes: 60)
        _ = core.applyCharge(request, now: 0)
        XCTAssertEqual(inhibit, 1)
        run(1...61)
        XCTAssertEqual(inhibit, 0)
        XCTAssertEqual(core.lastError, "Charging did not stop as expected, so the pause was ended.")
        XCTAssertNil(core.status(protocolVersion: 1).chargeRequest.pause)
        XCTAssertNil(store.load(ChargeRequest.self)?.pause, "a restart does not bring it back")
        XCTAssertFalse(core.needsTimer)
        let writes = inhibitWrites
        _ = core.applyCharge(request, now: 62)
        run(63...70)
        XCTAssertEqual(inhibitWrites, writes, "the same request again is no reason to try again")
    }

    func testALimitThatFailedLeavesNothingRunning() {
        inputs.isCharging = true
        _ = core.applyCharge(limit, now: 0)
        run(1...61)
        XCTAssertEqual(inhibit, 0)
        XCTAssertEqual(core.lastError, "Charging did not stop as expected, so the charge limit was turned off.")
        XCTAssertFalse(core.needsTimer)
    }

    /// Firmware can clear the key, for example on plugging in again.
    func testChargingThatStartsAgainIsStoppedOnceMore() {
        _ = core.applyCharge(pause(minutes: 60), now: 0)
        run(1...100)
        XCTAssertEqual(inhibitWrites, 1)
        port.externallySet(KeyWhitelist.chargeInhibit, 0)
        inputs.isCharging = true
        run(101...103)
        XCTAssertEqual(inhibit, 1)
        XCTAssertEqual(inhibitWrites, 2)
        inputs.isCharging = false
        run(104...200)
        XCTAssertNil(core.lastError)
        XCTAssertEqual(core.status(protocolVersion: 1).chargeAction, .dischargeOnAdapter)
        inputs.isCharging = true
        run(201...262)
        XCTAssertNotNil(core.lastError, "a second write that changes nothing is the end of it")
        XCTAssertEqual(inhibit, 0)
    }

    func testAFlickeringReadingDoesNotWriteAllTheTime() {
        _ = core.applyCharge(pause(minutes: 60), now: 0)
        for second in 1...120 {
            inputs.isCharging = second % 2 == 0
            run(second...second)
        }
        XCTAssertLessThanOrEqual(inhibitWrites, 13)
    }

    func testAPauseEndsOnTimeEvenIfTheClockIsSetBack() {
        _ = core.applyCharge(pause(minutes: 10), now: 0)
        run(1...60)
        clock.now -= 24 * 3600
        run(61...599)
        XCTAssertEqual(inhibit, 1)
        run(600...601)
        XCTAssertEqual(inhibit, 0)
        XCTAssertNil(core.status(protocolVersion: 1).chargeRequest.pause)
    }

    func testAPausePassedAlongWithAnotherChangeKeepsItsEnd() {
        var request = pause(minutes: 10)
        _ = core.applyCharge(request, now: 0)
        run(1...60)
        clock.now -= 24 * 3600
        request.limit = 90
        _ = core.applyCharge(request, now: 60)
        run(61...601)
        XCTAssertEqual(inhibit, 0)
    }

    func testANewPauseGetsItsOwnTime() {
        _ = core.applyCharge(pause(minutes: 1), now: 0)
        run(1...30)
        _ = core.applyCharge(pause(minutes: 10), now: 30)
        run(31...620)
        XCTAssertEqual(inhibit, 1)
        run(621...640)
        XCTAssertEqual(inhibit, 0)
    }

    /// Before sleep there is no next tick, and a battery left aside runs down unattended.
    func testChargingIsAllowedBeforeSleepEvenIfRefusedAtFirst() {
        final class Refusing: @unchecked Sendable { var left = 3 }
        let refusing = Refusing(), port = port
        core = ControlCore(
            inputs: inputs, port: port, keys: KeyWhitelist(port: port, fans: [0, 1]), journalStore: MemoryStore(), chargeStore: store,
            fanCapability: .available, chargeCapability: .available, wallClock: { [clock] in clock.now },
            pause: { _ in
                refusing.left -= 1
                if refusing.left == 0 { port.rejectKeys = [] }
            }
        )
        _ = core.applyCharge(pause(minutes: 60), now: 0)
        XCTAssertEqual(inhibit, 1)
        port.rejectKeys = [KeyWhitelist.chargeInhibit]
        core.willSleep(now: 1)
        XCTAssertEqual(inhibit, 0)
        core.didWake(now: 2)
        XCTAssertEqual(inhibit, 1, "the pause goes on after waking up")
    }

    func testChargingLeftOffByARunBeforeIsAllowedAgainEvenIfRefusedAtStart() {
        port.externallySet(KeyWhitelist.chargeInhibit, 1)
        let journal = MemoryStore()
        var left = RestoreJournal()
        left.originalChargeValue = 0
        _ = journal.save(left)
        core = makeCore(port: port, inputs: inputs, journal: journal)
        port.rejectAll = true
        core.start(now: 0)
        XCTAssertTrue(core.needsTimer)
        port.rejectAll = false
        run(1...2)
        XCTAssertEqual(inhibit, 0)
        XCTAssertNil(journal.data)
        XCTAssertFalse(core.needsTimer)
    }

    /// `CHIE` sets the adapter aside, so each change is heard and seen.
    func testAnUnreliableBatteryReadingDoesNotSwitchTheAdapterOnAndOff() {
        _ = core.applyCharge(pause(minutes: 60), now: 0)
        run(1...10)
        port.clearWrites()
        for second in 11...100 {
            inputs.percent = second % 5 == 0 ? nil : 80
            run(second...second)
        }
        XCTAssertEqual(inhibit, 0)
        XCTAssertEqual(port.writes.count, 1, "allowed once, and left there")
        inputs.percent = 80
        run(101...161)
        XCTAssertEqual(inhibit, 1)
    }

    func testChargingAloneReadsNoSensors() {
        _ = core.applyCharge(limit, now: 0)
        run(1...10)
        XCTAssertEqual(inputs.readingCalls, 0)
    }

    func testARunningChargingToolBlocksARequest() {
        let tool = KnownTool(name: "Battery tool", label: "b", controls: [.charging])
        core = makeCore(port: port, inputs: inputs, blockingTool: { $0 == .charging ? tool : nil })
        guard case let .failure(error) = core.applyCharge(limit, now: 0) else { return XCTFail("accepted") }
        XCTAssertEqual(error, .blocked("Battery tool"))
        guard case .success = core.applyCharge(.off, now: 0) else { return XCTFail("off is always possible") }
        XCTAssertTrue(port.writes.isEmpty)
    }
}
