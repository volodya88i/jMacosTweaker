import Core
@testable import HelperCore
import Shared
import XCTest

/// Taking fans over, giving them back, and what happens when either goes wrong.
final class HandBackTests: XCTestCase {
    private let running = KnownTool(name: "Fan tool", label: "a", controls: [.fans])

    // MARK: Keys

    func testTheOtherSpellingOfTheModeKeyIsFound() {
        let port = MockPort(modeKeyEnding: "md")
        let bench = Bench(port: port)
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(3)
        XCTAssertEqual(port.value("F0md"), 1)
        XCTAssertEqual(port.value("F1md"), 1)
        XCTAssertNil(bench.core.lastError)
        bench.core.restoreDefaults()
        XCTAssertNotEqual(port.value("F0md"), 1)
        let keys = KeyWhitelist(port: port, fans: [0, 1])
        XCTAssertTrue(keys.contains("F0md"))
        XCTAssertFalse(keys.contains("F0Md"), "only the spelling this Mac uses")
    }

    func testAModeKeyThatIsNotWritableIsNotUsed() {
        let port = MockPort()
        port.add(FanKeys.mode(1), 3, info: SMCKeyInfo(size: 1, type: "ui8 ", attributes: 0x80))
        XCTAssertEqual(KeyWhitelist(port: port, fans: [0, 1]).modes, [0: FanKeys.mode(0)])
    }

    /// The unlock takes all fans from macOS, so a fan nobody can control rules out the others.
    func testOneFanWithoutLimitsRulesOutControl() {
        let port = MockPort()
        let keys = KeyWhitelist(port: port, fans: [0])
        let probed = CapabilityProbe.fans(
            port: port, keys: keys, reported: 2, limits: [0: FanLimits(minimum: 2317, maximum: 7826)], model: "x", osMajor: 27, allowUnverified: true
        )
        XCTAssertFalse(probed.isAvailable)
    }

    // MARK: Taking over

    func testAMacThatTakesManualModeDirectlyIsNotUnlocked() {
        let port = MockPort()
        port.refusesManualWhileLocked = false
        let bench = Bench(port: port)
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(5)
        XCTAssertEqual(bench.mode(0), 1)
        XCTAssertFalse(port.writes.contains { $0.key == KeyWhitelist.unlock && $0.value == 1 })
        bench.apply(allFans(.system))
        XCTAssertNotEqual(bench.mode(0), 1)
    }

    func testAMacThatDoesNotKeepItIsUnlockedAfterAll() {
        let port = MockPort()
        port.refusesManualWhileLocked = false
        let bench = Bench(port: port)
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(1) {
            port.externallySet(FanKeys.mode(0), 3)
            port.externallySet(FanKeys.mode(1), 3)
        }
        bench.run(3)
        XCTAssertEqual(port.value(KeyWhitelist.unlock), 1)
        XCTAssertEqual(bench.mode(0), 1)
        bench.core.restoreDefaults()
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertTrue(bench.isLocked)
    }

    func testAFanHeldByAnotherProgramIsLeftAlone() {
        let port = MockPort()
        port.externallySet(FanKeys.mode(1), 1)
        port.externallySet(FanKeys.target(1), 5000)
        let bench = Bench(port: port)
        XCTAssertEqual(bench.status.notice, "Another program holds fan 2 in manual mode.")
        XCTAssertEqual(bench.apply(allFans(.maximum)), .heldByAnotherProgram(1))
        bench.run(5)
        XCTAssertTrue(port.writes.isEmpty)
        XCTAssertNil(bench.apply(allFans(.system)), "Auto asks for nothing, so it is never refused")
        port.externallySet(FanKeys.mode(1), 3)
        XCTAssertNil(bench.status.notice)
        XCTAssertNil(bench.apply(allFans(.maximum)))
    }

    func testOurOwnFansAreNotTakenForSomeoneElses() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(3)
        XCTAssertNil(bench.status.notice)
        XCTAssertNil(bench.apply(allFans(.constant(percent: 50))))
        bench.core.willSleep(now: bench.now)
        XCTAssertNil(bench.status.notice)
    }

    func testARunningToolBlocksARequest() {
        let tool = running
        let bench = Bench(blockingTool: { $0 == .fans ? tool : nil })
        XCTAssertEqual(bench.apply(allFans(.maximum)), .blocked("Fan tool"))
        XCTAssertNil(bench.apply(allFans(.system)))
        XCTAssertTrue(bench.port.writes.isEmpty)
    }

    // MARK: Giving back

    /// Some Macs accept a mode at once and change it seconds later, also after the fan was given back.
    func testAManualModeThatArrivesLateIsUndone() {
        let port = MockPort()
        port.ignoreWrites = true
        port.refusesManualWhileLocked = false
        let bench = Bench(port: port)
        bench.apply(allFans(.constant(percent: 30)))
        bench.apply(allFans(.system))
        port.ignoreWrites = false
        XCTAssertTrue(bench.core.needsTimer, "still watching")
        port.externallySet(FanKeys.mode(0), 1)
        bench.run(2)
        XCTAssertNotEqual(bench.mode(0), 1)
        bench.run(20)
        XCTAssertFalse(bench.core.needsTimer)
        XCTAssertNil(bench.journal.data)
    }

    func testExitRightAfterUnlockingWaitsForIt() {
        let port = MockPort()
        port.unlockDelayTicks = 5
        let bench = Bench(port: port)
        bench.apply(allFans(.constant(percent: 30)))
        bench.core.prepareForExit()
        for _ in 0..<20 { port.firmwareTick() }
        XCTAssertTrue(bench.isLocked)
        XCTAssertNotEqual(bench.mode(0), 1)
    }

    /// The uninstaller stops if the restore record is still there after the helper has ended.
    func testANormalExitLeavesNoRecordBehind() {
        let held = Bench()
        held.apply(allFans(.constant(percent: 30)))
        held.run(5)
        held.core.prepareForExit()
        XCTAssertNil(held.journal.data)

        let port = MockPort()
        port.unlockDelayTicks = 1000
        let unlocking = Bench(port: port)
        unlocking.apply(allFans(.constant(percent: 30)))
        XCTAssertNotNil(unlocking.journal.data)
        unlocking.core.prepareForExit()
        XCTAssertNil(unlocking.journal.data, "an unlock that never showed is not waited for beyond the exit")

        let stuck = Bench()
        stuck.apply(allFans(.constant(percent: 30)))
        stuck.port.rejectKeys = [FanKeys.mode(0)]
        stuck.core.prepareForExit()
        XCTAssertNotNil(stuck.journal.data, "a fan that is still in manual mode keeps it")
    }

    func testAHandBackRefusedAtFirstIsRepeatedBeforeSleep() {
        final class Refusing: @unchecked Sendable { var left = 4 }
        let port = MockPort(), refusing = Refusing()
        let core = ControlCore(
            inputs: MockInputs(), port: port, keys: KeyWhitelist(port: port, fans: [0, 1]), journalStore: MemoryStore(), chargeStore: MemoryStore(),
            fanCapability: .available, chargeCapability: .available,
            pause: { _ in
                refusing.left -= 1
                if refusing.left == 0 { port.rejectKeys = [] }
            }
        )
        core.clientConnected(testClient, now: 0)
        _ = core.applyFans(allFans(.constant(percent: 30)), from: testClient, now: 0)
        port.rejectKeys = [FanKeys.mode(0), FanKeys.mode(1)]
        core.willSleep(now: 1)
        XCTAssertEqual(port.value(FanKeys.mode(0)), 3)
        XCTAssertEqual(port.value(KeyWhitelist.unlock), 0)
    }

    func testSleepDoesNotWaitForEver() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.port.rejectAll = true
        bench.core.willSleep(now: 1)
        XCTAssertNotNil(bench.journal.data, "the record stays for the next start")
        bench.port.rejectAll = false
        bench.core.didWake(now: 2)
        XCTAssertEqual(bench.mode(0), 1, "and the request goes on")
    }

    // MARK: Sleep

    func testWakingUpForgetsTheHeatFromBefore() {
        let bench = Bench()
        bench.apply(allFans(.curve(lazyCurve)))
        bench.run(20, cpu: 105)
        XCTAssertNotNil(bench.status.supervisorReason)
        bench.core.willSleep(now: bench.now)
        bench.inputs.cpu = 60
        bench.core.didWake(now: bench.now + 1)
        XCTAssertNil(bench.status.supervisorReason)
        XCTAssertFalse(bench.core.status(protocolVersion: 1).fansUnderControl.isEmpty)
    }

    func testALostWakeMessageDoesNotEndControlForGood() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.core.willSleep(now: 10)
        _ = bench.core.applyFans(allFans(.constant(percent: 30)), from: testClient, now: 20)
        XCTAssertEqual(bench.mode(0), 3, "on the way to sleep nothing is taken over")
        _ = bench.core.applyFans(allFans(.constant(percent: 30)), from: testClient, now: 90)
        XCTAssertEqual(bench.mode(0), 1)
        XCTAssertTrue(bench.core.needsTimer)
    }

    // MARK: Trouble

    func testAFaultIsTriedAgainAndThenGivenUp() {
        let bench = Bench()
        bench.port.rejectKeys = [KeyWhitelist.unlock]
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(20)
        XCTAssertEqual(bench.core.lastError, "Enabling manual fan control did not take effect. Fans went back to system control. Next try in 1 min.")
        XCTAssertNotNil(bench.status.fanRequest)
        let attempts = bench.port.writes.count
        bench.run(40)
        XCTAssertEqual(bench.port.writes.count, attempts, "quiet until then")
        bench.port.rejectKeys = []
        bench.run(40)
        XCTAssertEqual(bench.mode(0), 1, "it works on the next try")
        XCTAssertNil(bench.core.lastError)

        bench.apply(allFans(.system))
        bench.port.rejectKeys = [KeyWhitelist.unlock]
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(60 + 300 + 900 + 5 * 20)
        XCTAssertNil(bench.status.fanRequest, "three more tries are enough")
        XCTAssertFalse(bench.core.needsTimer, "and nothing is left running")
        XCTAssertEqual(bench.core.lastError, "Enabling manual fan control did not take effect. Fans went back to system control.")
    }

    func testAToolThatStartedMeanwhileKeepsTheFans() {
        final class Started: @unchecked Sendable { var tool: KnownTool? }
        let started = Started(), tool = running
        let bench = Bench(blockingTool: { _ in started.tool })
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(3)
        bench.run(12) { bench.port.externallySet(FanKeys.mode(0), 0) }
        XCTAssertNotNil(bench.core.lastError)
        started.tool = tool
        bench.port.clearWrites()
        bench.run(80)
        XCTAssertFalse(bench.port.writes.contains { $0.key == FanKeys.mode(0) && $0.value == 1 })
        XCTAssertTrue(bench.core.lastError?.hasPrefix("Fan tool is running") ?? false)
    }

    /// A tool that writes every other second never differs twice in a row.
    func testAToolThatWritesEveryOtherSecondIsNoticed() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(5)
        var second = 0
        bench.run(20) {
            second += 1
            if second % 2 == 0 { bench.port.externallySet(FanKeys.target(0), 6000) }
        }
        XCTAssertTrue(bench.core.lastError?.contains("another tool took it back") ?? false)
        XCTAssertEqual(bench.mode(0), 3)
    }

    func testAWriteLostNowAndThenIsRepaired() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(10)
        var second = 0
        bench.run(600) {
            second += 1
            if second % 30 == 0 { bench.port.externallySet(FanKeys.target(0), 6000) }
        }
        XCTAssertNil(bench.core.lastError)
        XCTAssertEqual(bench.target(0), Bench.rpm(30), accuracy: 1)
    }

    func testAFanThatStandsStillEndsControl() {
        let bench = Bench()
        bench.port.add(FanKeys.actual(0), 0)
        bench.port.add(FanKeys.actual(1), 3000)
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(25)
        XCTAssertNil(bench.core.lastError, "a fan needs time to spin up")
        bench.run(10)
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertTrue(bench.core.lastError?.hasPrefix("Fan 1 should turn at") ?? false, bench.core.lastError ?? "none")
    }

    func testAFanThatSpinsUpLateIsFine() {
        let bench = Bench()
        bench.port.add(FanKeys.actual(0), 0)
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(20)
        bench.port.externallySet(FanKeys.actual(0), 2300)
        bench.run(60)
        XCTAssertNil(bench.core.lastError)
        XCTAssertEqual(bench.mode(0), 1)
    }
}

final class WatchdogTests: XCTestCase {
    private func looks(_ watchdog: Watchdog, until limit: Int = 200) -> Int? {
        (1...limit).first { _ in watchdog.look() }
    }

    func testAHangIsNoticedWithinFifteenSeconds() {
        let watchdog = Watchdog()
        watchdog.begin(isLong: false)
        watchdog.end(expectsMore: true)
        XCTAssertEqual(looks(watchdog).map { Double($0) * Watchdog.interval }, 15)
    }

    func testAHangInsideTheVeryFirstStepIsNoticed() {
        let watchdog = Watchdog()
        watchdog.begin(isLong: false)
        XCTAssertEqual(looks(watchdog), 5)
    }

    func testALoopThatWorksIsLeftAlone() {
        let watchdog = Watchdog()
        for _ in 0..<100 {
            watchdog.begin(isLong: false)
            watchdog.end(expectsMore: true)
            XCTAssertFalse((1...4).contains { _ in watchdog.look() })
        }
    }

    func testAnIdleHelperIsNotWatched() {
        let watchdog = Watchdog()
        XCTAssertNil(looks(watchdog))
        watchdog.begin(isLong: false)
        watchdog.end(expectsMore: false)
        XCTAssertNil(looks(watchdog))
    }

    /// Listing every sensor for the first time took almost a minute at boot.
    func testTheFirstListingMayTakeAMinute() {
        let bench = Bench()
        XCTAssertFalse(bench.core.listsSensorsNext, "nothing to list for an idle helper")
        let watchdog = Watchdog()
        watchdog.begin(isLong: true)
        XCTAssertGreaterThan(looks(watchdog).map { Double($0) * Watchdog.interval } ?? 0, 90)
        bench.apply(allFans(.constant(percent: 30)))
        XCTAssertFalse(bench.core.listsSensorsNext, "listed by now")
        bench.core.willSleep(now: 1)
        XCTAssertFalse(bench.core.needsTimer, "asleep")
        bench.core.didWake(now: 2)
        XCTAssertTrue(bench.core.hasReadSensors)
    }
}
