import Core
import Shared
import XCTest

/// What the fans are set to, and what is sent to the helper, have to be the same thing.
@MainActor
final class FanStateTests: XCTestCase {
    // MARK: One mode per fan

    func testAChoiceInThePopoverReachesFansThatWereSetSeparately() {
        let bench = TestBench { $0.stored.fan.linked = false; $0.stored.fan.perFan = [0: .system, 1: .constant] }
        bench.control.select(preset: .maximum)
        XCTAssertEqual(bench.control.buildFanRequest().policies, [0: .maximum, 1: .maximum])
        XCTAssertTrue(bench.settings.stored.fan.linked)
    }

    func testThePowerSourceSwitchReachesFansThatWereSetSeparately() {
        let bench = TestBench {
            $0.stored.fan.linked = false
            $0.stored.fan.perFan = [0: .system, 1: .system]
            $0.stored.fan.switchByPowerSource = true
            $0.stored.fan.presetOnAdapter = .maximum
        }
        bench.plugIn(true)
        XCTAssertEqual(bench.control.buildFanRequest().policies, [0: .maximum, 1: .maximum])
    }

    func testUnlinkingKeepsWhatTheFansAreDoing() {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.control.setLinked(false)
        XCTAssertEqual(bench.control.buildFanRequest().policies, [0: .maximum, 1: .maximum])
        bench.control.select(preset: .constant, fan: 1)
        XCTAssertEqual(bench.control.buildFanRequest().policies, [0: .maximum, 1: .constant(percent: 0)])
    }

    func testLinkingAgainTakesTheFirstFansModeAndNotAForgottenOne() {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.control.setLinked(false)
        bench.control.select(preset: .system, fan: 0)
        bench.control.select(preset: .system, fan: 1)
        bench.control.setLinked(true)
        XCTAssertEqual(bench.control.buildFanRequest().policies, [0: .system, 1: .system], "Max was hours ago")
    }

    func testEditingTheCurveLeavesFansOnOtherModesAlone() {
        let bench = TestBench { $0.stored.fan.linked = false; $0.stored.fan.perFan = [0: .custom, 1: .maximum] }
        bench.control.setCustomCurve(FanPreset.silent.curve!)
        XCTAssertEqual(bench.settings.stored.fan.perFan[1], .maximum)
        XCTAssertFalse(bench.settings.stored.fan.linked)
    }

    // MARK: Wanted and held

    func testTheSavedModeIsSentWhenAPageFindsTheHelperLater() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.tools.found = [FakeTools.fanTool]
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        await bench.settle()
        XCTAssertEqual(bench.helper.fanRequests.count, 0, "another tool is running")
        bench.tools.found = []
        await bench.control.refresh()
        let sent = await bench.wait { bench.held == [0: .maximum, 1: .maximum] }
        XCTAssertTrue(sent, "opening a page found that the other tool is gone")
    }

    func testAnImportReachesTheHelper() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.control.start()
        let started = await bench.wait { bench.held?[0] == .maximum }
        XCTAssertTrue(started)
        bench.settings.stored.fan.preset = .system
        bench.settings.stored.charge.enabled = true
        bench.control.settingsChanged()
        let handedBack = await bench.wait { bench.held?[0] == .system && bench.helper.status.chargeRequest.enabled }
        XCTAssertTrue(handedBack)
    }

    func testAChangeWhileTheHelperIsSilentIsMadeUpFor() async {
        let bench = TestBench()
        bench.control.start()
        bench.control.setScenarioFan(.maximum)
        let started = await bench.wait { bench.held?[0] == .maximum }
        XCTAssertTrue(started)
        bench.helper.behavior = .isSilent
        await bench.control.helper.refresh()
        bench.control.setScenarioFan(nil)
        await bench.settle()
        bench.helper.behavior = .answers
        await bench.control.helper.refresh()
        let ended = await bench.wait { bench.held?[0] == .system }
        XCTAssertTrue(ended, "the scenario's Max ended while the helper did not answer")
    }

    func testARefusedRequestIsNotRepeatedByItself() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.helper.behavior = .refuses
        bench.control.start()
        _ = await bench.wait { !bench.helper.fanRequests.isEmpty }
        for _ in 0..<3 {
            await bench.control.refresh()
            bench.helper.status.targets[0] = Double(bench.helper.fanRequests.count) + .random(in: 0...1)
            await bench.settle()
        }
        XCTAssertEqual(bench.helper.fanRequests.count, 1)
    }

    /// At 110 °C the helper gives the fans back to macOS and drops the request. Only the owner may ask again.
    func testAModeTheHelperGaveUpDoesNotComeBackByItself() async {
        let bench = TestBench { $0.stored.fan.preset = .custom }
        bench.control.start()
        _ = await bench.wait { bench.held != nil }
        bench.helper.status.fanRequest = nil
        bench.helper.status.lastError = "Too hot, so fans went back to macOS control."
        await bench.control.helper.refresh()
        await bench.settle()
        // One missed answer in between changes nothing about that.
        bench.helper.behavior = .isSilent
        await bench.control.helper.refresh()
        bench.helper.behavior = .answers
        await bench.control.helper.refresh()
        await bench.settle()
        XCTAssertNil(bench.held)
        bench.control.select(preset: .custom)
        let back = await bench.wait { bench.held != nil }
        XCTAssertTrue(back, "the owner pressed the same mode again")
    }

    func testARequestWithoutAnAnswerIsMadeAgainWithPauses() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.helper.ignoresRequests = true
        bench.control.start()
        await bench.settle()
        XCTAssertNil(bench.held)
        bench.helper.ignoresRequests = false
        let sent = await bench.wait(8) { bench.held != nil }
        XCTAssertTrue(sent)
    }

    func testAHelperThatKeepsRestartingIsLeftAlone() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        bench.control.start()
        _ = await bench.wait { bench.held != nil }
        await bench.settle()
        for minute in 0..<3 {
            bench.helper.status.fanRequest = nil
            bench.control.helperRestarted(at: Date().addingTimeInterval(Double(minute) * 60))
            let back = await bench.wait { bench.held != nil }
            XCTAssertTrue(back, "restart \(minute + 1)")
            await bench.settle()
        }
        bench.helper.status.fanRequest = nil
        bench.control.helperRestarted(at: Date().addingTimeInterval(200))
        await bench.settle()
        await bench.control.refresh()
        await bench.settle()
        XCTAssertNil(bench.held)
    }

    func testAnImportedLimitDoesNotEndAPause() async {
        let bench = TestBench()
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        bench.control.pauseCharging(for: 3600, untilPercent: 40)
        _ = await bench.wait { bench.control.chargePause != nil }
        bench.settings.stored.charge.enabled = true
        bench.control.settingsChanged()
        let sent = await bench.wait { bench.helper.status.chargeRequest.enabled }
        XCTAssertTrue(sent)
        XCTAssertEqual(bench.helper.status.chargeRequest.pause?.untilPercent, 40)
        bench.control.resumeCharging()
        let ended = await bench.wait { bench.helper.status.chargeRequest.pause == nil }
        XCTAssertTrue(ended)
    }

    func testAFinishedTopUpIsNotStartedAgain() async {
        let bench = TestBench { $0.stored.charge.enabled = true }
        bench.control.start()
        _ = await bench.wait { bench.helper.status.chargeRequest.enabled }
        bench.control.updateCharge { $0.topUp = true }
        _ = await bench.wait { bench.helper.status.chargeRequest.topUp }
        bench.helper.status.chargeRequest.topUp = false
        let count = bench.helper.chargeRequests.count
        await bench.control.helper.refresh()
        let noticed = await bench.wait { !bench.settings.stored.charge.topUp }
        XCTAssertTrue(noticed)
        await bench.settle()
        XCTAssertEqual(bench.helper.chargeRequests.count, count)
    }

    func testAScenarioGetsItsModeAgainAfterRestoreDefaults() async {
        let bench = TestBench()
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        bench.control.setScenarioFan(.maximum)
        _ = await bench.wait { bench.held != nil }
        bench.control.restoreDefaults()
        bench.control.setScenarioFan(nil)
        _ = await bench.wait { bench.held == nil }
        await bench.settle()
        bench.control.setScenarioFan(.maximum)
        let sent = await bench.wait { bench.held != nil }
        XCTAssertTrue(sent)
    }

    // MARK: Power source

    func testStartingTheAppAgainKeepsAModeChosenByHand() {
        let defaults = MemoryDefaults()
        let first = TestBench(defaults) { $0.stored.fan.switchByPowerSource = true; $0.stored.fan.presetOnAdapter = .maximum }
        first.plugIn(true)
        first.control.select(preset: .custom)
        let second = TestBench(defaults)
        second.plugIn(true)
        XCTAssertEqual(second.settings.stored.fan.preset, .custom)
        second.plugIn(false)
        XCTAssertEqual(second.settings.stored.fan.preset, .system, "unplugging still switches")
    }

    func testAChoiceForTheOtherSourceLeavesThisOneAlone() {
        let bench = TestBench { $0.stored.fan.switchByPowerSource = true; $0.stored.fan.presetOnAdapter = .maximum }
        bench.plugIn(true)
        bench.control.select(preset: .custom)
        bench.settings.stored.fan.presetOnBattery = .maximum
        bench.control.powerChoiceChanged(for: .battery)
        XCTAssertEqual(bench.settings.stored.fan.preset, .custom)
    }

    // MARK: What views show

    func testTheOverviewNamesWhatReallySetsTheFans() async {
        let bench = TestBench { $0.stored.fan.preset = .maximum }
        XCTAssertEqual(bench.control.sharedFanTitle, FanPreset.maximum.title)
        bench.control.setLinked(false)
        XCTAssertNil(bench.control.sharedFanTitle)
        XCTAssertNil(bench.control.mode(of: nil), "nothing is selected in the popover")
        XCTAssertEqual(bench.control.mode(of: 1), .maximum)
        bench.control.select(preset: .constant, fan: 1)
        XCTAssertTrue(bench.control.uses(.constant), "its slider is needed")
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        bench.control.setScenarioFan(.auto)
        XCTAssertEqual(bench.control.sharedFanTitle, FanPreset.system.title)
    }
}
