import Core
import XCTest

@MainActor
final class GraphTests: XCTestCase {
    func testFewSamplesStandAtTheRightEdge() {
        XCTAssertEqual(GraphSpace.x(2, of: 3, width: 390), 390)
        XCTAssertEqual(GraphSpace.x(0, of: 3, width: 390), 370)
        XCTAssertEqual(GraphSpace.x(0, of: 120, width: 390), 0)
        XCTAssertEqual(GraphSpace.index(at: 1, of: 3), 2)
        XCTAssertEqual(GraphSpace.index(at: 0, of: 3), 0, "the empty left side reads the oldest")
        for index in [0, 40, 119] { XCTAssertEqual(GraphSpace.index(at: GraphSpace.x(index, of: 120, width: 1), of: 120), index) }
    }

    // MARK: Movement

    private let size = CGSize(width: 390, height: 50)

    private func moved(_ point: CGPoint, from drawn: GraphShift.Frame, to shown: GraphShift.Frame) -> CGPoint {
        point.applying(GraphShift.transform(from: drawn, to: shown, size: size))
    }

    func testAGraphAtRestIsWhereItWasDrawn() {
        let frame = GraphShift.Frame(newest: 200, across: 119, bottom: 30, top: 90)
        XCTAssertEqual(GraphShift.transform(from: frame, to: frame, size: size), .identity)
    }

    func testANewSampleStartsOneSlotToTheRight() {
        let drawn = GraphShift.Frame(newest: 201, across: 39, bottom: 0, top: 100)
        var before = drawn
        before.newest = 200
        XCTAssertEqual(moved(CGPoint(x: 380, y: 10), from: drawn, to: before).x, 390, accuracy: 1e-9, "the sample before was at the edge")
        before.newest = 20
        XCTAssertEqual(moved(CGPoint(x: 370, y: 10), from: drawn, to: before).x, 390, accuracy: 1e-9, "after a pause it moves by two samples")
    }

    func testANewScaleStartsFromTheOldOne() {
        let drawn = GraphShift.Frame(newest: 5, across: 39, bottom: 20, top: 100)
        let before = GraphShift.Frame(newest: 5, across: 39, bottom: 40, top: 80)
        // 60 lies in the middle of both. 40 was the lower edge.
        XCTAssertEqual(moved(CGPoint(x: 100, y: 25), from: drawn, to: before).y, 25, accuracy: 1e-9)
        XCTAssertEqual(moved(CGPoint(x: 100, y: 37.5), from: drawn, to: before).y, 50, accuracy: 1e-9)
        XCTAssertEqual(moved(CGPoint(x: 100, y: 37.5), from: drawn, to: before).x, 100, accuracy: 1e-9)
    }

    func testPowerDriftsFasterWithMoreWatts() {
        XCTAssertEqual(PowerStream.speed(nil), 0)
        XCTAssertEqual(PowerStream.speed(0), 0)
        XCTAssertGreaterThan(PowerStream.speed(5), 10)
        XCTAssertGreaterThan(PowerStream.speed(90), PowerStream.speed(30))
        XCTAssertLessThanOrEqual(PowerStream.speed(1000), 65)
    }

    private func fan(_ rpm: Double) -> FanSnapshot {
        FanSnapshot(index: 0, actualRPM: rpm, minimumRPM: 2000, maximumRPM: 7000, targetRPM: 0, mode: 0)
    }

    func testTheFanBarGoesFromMinToMax() {
        XCTAssertEqual(FanTile.fraction(fan(0)), 0)
        XCTAssertGreaterThan(FanTile.fraction(fan(2000)), 0, "turning is never empty")
        XCTAssertLessThan(FanTile.fraction(fan(2000)), 0.01)
        XCTAssertEqual(FanTile.fraction(fan(4500)), 0.5, accuracy: 1e-9)
    }

    func testAnIdleMacDrawsALowGraph() {
        XCTAssertEqual(WidgetView.range(.cpu, [1, 2, 3]), 0...100)
        XCTAssertEqual(WidgetView.range(.network, [10, 50]), 0...50)
    }

    func testStorageCountsLikeTheFinder() {
        XCTAssertEqual(Format.storage(412_300_000_000), "412 GB")
        XCTAssertTrue(["1.2 TB", "1,2 TB"].contains(Format.storage(1_200_000_000_000)))
    }
}
