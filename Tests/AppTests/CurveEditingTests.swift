import Core
import Shared
import XCTest

final class CurveEditingTests: XCTestCase {
    private let curve = FanCurve(points: [
        CurvePoint(temperature: 50, percent: 20), CurvePoint(temperature: 70, percent: 40), CurvePoint(temperature: 90, percent: 100)
    ])

    func testAPointStaysBetweenItsNeighbors() {
        let right = CurveEditing.moved(curve, index: 1, temperature: 50, percent: 90)
        XCTAssertEqual(right.points[1].temperature, 89)
        XCTAssertLessThanOrEqual(right.points[1].percent, 100)
        let left = CurveEditing.moved(curve, index: 1, temperature: -50, percent: -90)
        XCTAssertEqual(left.points[1].temperature, 51)
        XCTAssertGreaterThanOrEqual(left.points[1].percent, 20)
        XCTAssertEqual(CurveEditing.moved(curve, index: 7, percent: 5), curve)
    }

    func testANewPointHalfwayDoesNotChangeTheCurve() throws {
        let result = try XCTUnwrap(CurveEditing.splitting(curve, after: 0))
        XCTAssertEqual(result.index, 1)
        XCTAssertEqual(result.curve.points[1], CurvePoint(temperature: 60, percent: 30))
        for temperature in stride(from: 40.0, through: 100, by: 5) {
            XCTAssertEqual(CurveMath.percent(at: temperature, curve: result.curve), CurveMath.percent(at: temperature, curve: curve), accuracy: 0.01)
        }
        XCTAssertEqual(CurveEditing.splitting(curve, after: 2)?.curve.points.last?.temperature, 95)
        let close = FanCurve(points: [CurvePoint(temperature: 60, percent: 30), CurvePoint(temperature: 61, percent: 30)])
        XCTAssertNil(CurveEditing.splitting(close, after: 0))
    }

    func testTwoPointsAlwaysStay() throws {
        let two = try XCTUnwrap(CurveEditing.removing(1, from: curve))
        XCTAssertEqual(two.points.map(\.temperature), [50, 90])
        XCTAssertNil(CurveEditing.removing(0, from: two))
        XCTAssertNil(CurveEditing.adding(CurvePoint(temperature: 50.4, percent: 50), to: curve))
    }
}
