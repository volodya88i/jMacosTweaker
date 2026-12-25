import Core
import Foundation
import XCTest

final class EnforcedChargeLimitTests: XCTestCase {
    private func file(_ policies: [[String: Any]]) throws -> Data {
        let archive: [String: Any] = ["$version": 100_000, "$archiver": "NSKeyedArchiver", "$objects": ["$null"] + policies as [Any]]
        let inner = try PropertyListSerialization.data(fromPropertyList: archive, format: .binary, options: 0)
        return try PropertyListSerialization.data(fromPropertyList: ["policies": inner, "bootSessionUUID": "x"], format: .binary, options: 0)
    }

    func testReadsWhatPowerdHolds() throws {
        XCTAssertEqual(EnforcedChargeLimit.parse(try file([])), [])
        XCTAssertEqual(EnforcedChargeLimit.parse(try file([["soclimit": 75, "terminated": false], ["soclimit": 80, "terminated": true]])), [75])
        XCTAssertNil(EnforcedChargeLimit.parse(Data("no".utf8)))
    }

    func testALimitCountsOnlyWhenPowerdHoldsIt() {
        func standing(_ limit: Int?, _ enforced: [Int]?, adapter: Bool = true, waited: TimeInterval = 5) -> ChargeLimitStanding {
            .of(limit: limit, enforced: enforced, onAdapter: adapter, waited: waited)
        }
        XCTAssertEqual(standing(nil, []), .regular)
        XCTAssertEqual(standing(80, []), .regular)
        XCTAssertEqual(standing(75, [75]), .inForce)
        XCTAssertEqual(standing(75, [80]), .takingOver)
        XCTAssertEqual(standing(75, [80], waited: 200), .unconfirmed)
        XCTAssertEqual(standing(75, nil, waited: 200), .unconfirmed)
        XCTAssertEqual(standing(75, [], adapter: false, waited: 200), .whenPluggedIn)
    }

    func testOnlyTheVersionThatWasReadIsOffered() {
        XCTAssertTrue(LowChargeLimit.isSupported(osMajor: 27))
        XCTAssertFalse(LowChargeLimit.isSupported(osMajor: 26))
        XCTAssertFalse(LowChargeLimit.isSupported(osMajor: 28))
        XCTAssertTrue(LowChargeLimit.options.allSatisfy(LowChargeLimit.range.contains))
    }
}
