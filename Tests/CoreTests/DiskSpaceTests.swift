import Core
import XCTest

final class DiskSpaceTests: XCTestCase {
    func testTheStartupDiskHasRoomAndASize() throws {
        let space = try XCTUnwrap(DiskSpace.read())
        XCTAssertGreaterThan(space.total, 100_000_000_000)
        XCTAssertGreaterThan(space.free, 0)
        XCTAssertLessThan(space.free, space.total)
        XCTAssertEqual(DiskSpace(free: 250, total: 1000).usage, 0.75, accuracy: 1e-9)
        XCTAssertEqual(DiskSpace(free: 1, total: 0).usage, 0)
    }
}
