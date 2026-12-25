import Core
@testable import HelperCore
import Shared
import XCTest

/// Requests that replace one another, and whose they are.
final class RequestTests: XCTestCase {
    private let other = ClientID(process: Data([2]), user: 501)

    // MARK: Changing a running request

    func testMovingASliderDoesNotLookLikeAnotherToolAtWork() {
        let bench = Bench()
        bench.port.lateTargets = true
        bench.apply(allFans(.constant(percent: 10)))
        bench.run(3) { bench.port.settleLateValues() }
        for step in 1...50 {
            // Ten requests a second, and a target shows only after a second.
            if step % 10 == 0 { bench.port.settleLateValues() }
            _ = bench.core.applyFans(allFans(.constant(percent: 10 + Double(step))), from: testClient, now: bench.now + Double(step) / 10)
            // Each time, because the next request would clear the fault.
            XCTAssertNil(bench.core.lastError, "step \(step)")
        }
        XCTAssertEqual(bench.mode(0), 1)
        XCTAssertGreaterThan(bench.target(0), Bench.rpm(10) + 1000)
    }

    func testACalmerResponseTakesEffectAtOnce() {
        let bench = Bench()
        let steep = FanCurve(points: [.init(temperature: 60, percent: 0), .init(temperature: 80, percent: 100)])
        bench.apply(fans(.curve(steep), .curve(steep), response: .fast))
        bench.run(30, cpu: 62)
        bench.run(8, cpu: 80)
        let before = bench.target(0)
        bench.apply(fans(.curve(steep), .curve(steep), response: .calm))
        bench.run(3)
        XCTAssertGreaterThan(bench.target(0), before)
        XCTAssertLessThanOrEqual(bench.target(0), before + 3 * FanResponse.calm.rampUpPerSecond + 1, "no jump past the ramp")
    }

    func testAChangeOfResponseDoesNotStopOrRushTheFans() {
        let bench = Bench()
        bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), response: .normal))
        bench.run(60, cpu: 70)
        let settled = bench.target(0)
        for response in [FanResponse.fast, .calm, .normal] {
            bench.apply(fans(.curve(balancedCurve), .curve(balancedCurve), response: response))
            XCTAssertEqual(bench.mode(0), 1, "still held")
            XCTAssertEqual(bench.target(0), settled, accuracy: 60)
            bench.run(3)
            XCTAssertEqual(bench.target(0), settled, accuracy: 60)
        }
    }

    /// The minute below the curve's start is not begun again by a request that changes nothing about it.
    func testTheSameRequestAgainChangesNothing() {
        let bench = Bench()
        bench.apply(allFans(.curve(balancedCurve)))
        bench.run(20, cpu: 70)
        bench.inputs.cpu = 30
        for _ in 0..<12 {
            bench.run(6)
            bench.apply(allFans(.curve(balancedCurve)))
        }
        XCTAssertNotNil(bench.status.autoUntil)
        XCTAssertEqual(bench.mode(0), 3)
    }

    func testARepeatedRequestDoesNotExtendControlWithoutTemperatures() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(5)
        bench.inputs.cpu = nil
        for _ in 0..<4 {
            bench.run(2)
            if bench.status.fanRequest != nil { bench.apply(allFans(.constant(percent: 30))) }
        }
        XCTAssertNil(bench.status.fanRequest)
        XCTAssertEqual(bench.mode(0), 3)
    }

    func testResponseSetsHowFastFansSpeedUp() {
        var speeds: [FanResponse: Double] = [:]
        for response in FanResponse.allCases {
            let bench = Bench()
            let steep = FanCurve(points: [.init(temperature: 60, percent: 0), .init(temperature: 80, percent: 100)])
            bench.apply(fans(.curve(steep), .curve(steep), response: response))
            bench.run(30, cpu: 62)
            var last = bench.target(0), largest = 0.0
            for _ in 0..<(Int(response.spikeWindow) + 8) {
                bench.run(1, cpu: 80)
                largest = max(largest, bench.target(0) - last)
                last = bench.target(0)
            }
            speeds[response] = largest
        }
        for response in FanResponse.allCases { XCTAssertEqual(speeds[response]!, response.rampUpPerSecond, accuracy: 1, "\(response)") }
    }

    // MARK: Whose request it is

    func testAnotherConnectionDoesNotKeepControlAlive() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.core.clientConnected(other, now: 1)
        bench.core.clientDisconnected(testClient, now: 2)
        for second in 3...8 {
            bench.core.heartbeat(from: other, now: TimeInterval(second))
            bench.core.tick(now: TimeInterval(second))
        }
        XCTAssertEqual(bench.mode(0), 3)
        XCTAssertNil(bench.status.fanRequest)
        XCTAssertEqual(bench.status.appWentSilent, true)
    }

    func testHeartbeatsOfAnotherAppDoNotCount() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.core.clientConnected(other, now: 1)
        for second in 1...21 {
            bench.core.heartbeat(from: other, now: TimeInterval(second))
            bench.core.tick(now: TimeInterval(second))
        }
        XCTAssertEqual(bench.mode(0), 3, "the app that asked for control hangs")
        XCTAssertEqual(bench.status.appWentSilent, true)
    }

    func testAnotherConnectionLeavingEndsNothing() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.core.clientConnected(other, now: 1)
        bench.core.clientDisconnected(other, now: 2)
        bench.run(30)
        XCTAssertEqual(bench.mode(0), 1)
    }

    func testTheSameAppMayReconnect() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(3)
        // Both orders: the new connection can be there before the end of the old one is noticed.
        bench.core.clientDisconnected(testClient, now: bench.now)
        bench.run(2)
        bench.core.clientConnected(testClient, now: bench.now)
        bench.run(20)
        XCTAssertEqual(bench.mode(0), 1)
        bench.core.clientConnected(testClient, now: bench.now)
        bench.core.clientDisconnected(testClient, now: bench.now)
        bench.run(20)
        XCTAssertEqual(bench.mode(0), 1)
        bench.core.clientDisconnected(testClient, now: bench.now)
        bench.run(6)
        XCTAssertEqual(bench.mode(0), 3)
    }

    func testAReplacedAppTakesTheRequestOver() {
        let bench = Bench()
        bench.apply(allFans(.constant(percent: 30)))
        bench.run(3)
        bench.core.clientConnected(other, now: bench.now)
        _ = bench.core.applyFans(allFans(.constant(percent: 30)), from: other, now: bench.now)
        bench.core.clientDisconnected(testClient, now: bench.now)
        for second in 4...40 {
            bench.core.heartbeat(from: other, now: TimeInterval(second))
            bench.core.tick(now: TimeInterval(second))
        }
        XCTAssertEqual(bench.mode(0), 1)
        XCTAssertNotNil(bench.status.fanRequest)
    }

    func testOnlyTheUserAtTheScreenMayChangeSomething() {
        XCTAssertTrue(testClient.mayWrite(consoleUser: 501))
        XCTAssertFalse(testClient.mayWrite(consoleUser: 502), "someone else is at the screen")
        XCTAssertFalse(testClient.mayWrite(consoleUser: nil), "nobody is")
        XCTAssertFalse(ClientID(process: Data([3]), user: 0).mayWrite(consoleUser: 501), "not even root")
    }

    func testStatusFromAnOlderHelperStillDecodes() throws {
        let status = Bench().status
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(status)) as? [String: Any])
        object["notice"] = nil
        let decoded = try JSONDecoder().decode(HelperStatus.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.notice)
    }
}
