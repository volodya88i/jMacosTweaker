import Core
import Foundation
import HelperCore
import XCTest

/// Behaves like macOS 27: the client takes 80 to 100 only, and the service reads its number again when told to.
private final class FakeMacOSLimit: ChargeLimitPort, @unchecked Sendable {
    var enabled = 0
    var place = LimitScope.anyHost
    var values: [LimitScope: Int] = [:]
    var answers = true
    var acceptsClient = true
    var acceptsStore = true
    private(set) var inForce: Int?
    private(set) var calls: [String] = []

    func state() -> Int? { answers ? enabled : nil }

    func setSupported(_ limit: Int) -> Bool {
        calls.append("client \(limit)")
        guard acceptsClient, (80...100).contains(limit) else { return false }
        enabled = 1
        values[place] = limit
        inForce = limit
        return true
    }

    func switchOff() -> Bool {
        calls.append("off")
        enabled = 0
        inForce = nil
        return true
    }

    func stored(_ scope: LimitScope) -> Int? { values[scope] }

    func store(_ limit: Int, _ scope: LimitScope) -> Bool {
        calls.append("store \(limit)")
        guard acceptsStore else { return false }
        values[scope] = limit
        return true
    }

    func announce() -> Bool {
        inForce = values[place]
        return true
    }
}

final class LowChargeLimitTests: XCTestCase {
    private let macOS = FakeMacOSLimit()
    private var path = ""
    private var store: FileStore { FileStore(path: path) }
    private var control: LowChargeLimitControl { LowChargeLimitControl(port: macOS, store: store) }
    private var record: ChargeLimitRecord? { store.load(ChargeLimitRecord.self) }

    override func setUp() {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("limit-\(UUID().uuidString).json").path
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    func testAFirstLimitGoesThroughTheSupportedWayFirst() {
        XCTAssertNil(control.apply(75))
        XCTAssertEqual(macOS.calls, ["client 80", "store 75"])
        XCTAssertEqual(macOS.inForce, 75)
        XCTAssertEqual(record, ChargeLimitRecord(limit: 75, previous: nil))
        XCTAssertNil(control.undo())
        XCTAssertEqual(macOS.enabled, 0)
        XCTAssertNil(record)
    }

    func testTheEarlierLimitComesBackAlsoAfterSeveralOfOurs() {
        XCTAssertTrue(macOS.setSupported(90))
        XCTAssertNil(control.apply(75))
        XCTAssertNil(control.apply(60))
        XCTAssertEqual(macOS.inForce, 60)
        XCTAssertEqual(record?.previous, 90)
        XCTAssertNil(control.undo())
        XCTAssertEqual(macOS.inForce, 90)
    }

    func testItWritesWhereMacOSKeepsTheNumber() {
        macOS.place = .currentHost
        XCTAssertNil(control.apply(70))
        XCTAssertEqual(macOS.values, [.currentHost: 70])
    }

    func testALaterChoiceOfTheUserStays() {
        XCTAssertNil(control.apply(75))
        XCTAssertTrue(macOS.setSupported(95))
        XCTAssertNil(control.undo())
        XCTAssertEqual(macOS.inForce, 95)
        XCTAssertNil(record)
        XCTAssertNil(control.apply(65))
        XCTAssertEqual(record?.previous, 95)
    }

    func testAnotherAppsLowLimitIsLeftAlone() {
        XCTAssertTrue(macOS.setSupported(80))
        macOS.values[.anyHost] = 62
        XCTAssertNotNil(control.apply(75))
        XCTAssertEqual(macOS.values[.anyHost], 62)
        XCTAssertNil(record)
    }

    func testASingleFullChargeEndsWithANewLimit() {
        XCTAssertNil(control.apply(75))
        macOS.enabled = 2
        XCTAssertNil(control.apply(70))
        XCTAssertEqual(macOS.enabled, 1)
        XCTAssertEqual(macOS.inForce, 70)
        XCTAssertNil(record?.previous, "the 80 on the way is not the user's")
    }

    func testARefusedSecondLimitKeepsTheRecordOfTheFirst() {
        XCTAssertTrue(macOS.setSupported(90))
        XCTAssertNil(control.apply(75))
        macOS.enabled = 2
        macOS.acceptsClient = false
        XCTAssertNotNil(control.apply(70))
        XCTAssertEqual(record, ChargeLimitRecord(limit: 75, previous: 90))
    }

    func testRefusalsChangeNothing() {
        for limit in [0, 49, 80, 100, -5, 1000] { XCTAssertNotNil(control.apply(limit)) }
        macOS.answers = false
        XCTAssertNotNil(control.apply(75))
        XCTAssertEqual(macOS.calls, [])
        macOS.answers = true
        macOS.acceptsClient = false
        XCTAssertNotNil(control.apply(75))
        XCTAssertNil(record)
    }

    func testAFailedWritePutsTheEarlierLimitBack() {
        XCTAssertTrue(macOS.setSupported(85))
        macOS.acceptsStore = false
        XCTAssertNotNil(control.apply(75))
        XCTAssertEqual(macOS.inForce, 85)
        XCTAssertNil(record)
    }

    func testAnUndoThatFailsKeepsTheRecord() {
        XCTAssertTrue(macOS.setSupported(85))
        XCTAssertNil(control.apply(75))
        macOS.acceptsClient = false
        XCTAssertNotNil(control.undo())
        XCTAssertEqual(record?.previous, 85)
    }
}
