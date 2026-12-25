import Core
import Shared
import XCTest

@MainActor
final class ChargeLimitModelTests: XCTestCase {
    func testLowLimitsGoToTheHelperOneAfterTheOther() async {
        let bench = TestBench()
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        bench.control.setNativeChargeLimit(75)
        bench.control.setNativeChargeLimit(60)
        XCTAssertEqual(bench.control.nativeChargeLimit, 60, "shown at once")
        let sent = await bench.wait { bench.helper.chargeLimits.count == 2 }
        XCTAssertTrue(sent)
        XCTAssertEqual(bench.helper.chargeLimits, [75, 60])
        XCTAssertNil(bench.control.nativeChargeError)
    }

    func testARefusalIsSaid() async {
        let bench = TestBench()
        bench.control.start()
        _ = await bench.wait { bench.control.helper.state == .running }
        bench.helper.behavior = .refuses
        bench.control.setNativeChargeLimit(75)
        let said = await bench.wait { bench.control.nativeChargeError == "Not on this Mac." }
        XCTAssertTrue(said)
    }

    func testTheSliderFindsItsPlace() {
        let options = LowChargeLimit.options + [80, 85, 90, 95, 100]
        XCTAssertEqual(NativeChargeLimitPicker.nearest(50, in: options), 0)
        XCTAssertEqual(NativeChargeLimitPicker.nearest(100, in: options), options.count - 1)
        XCTAssertEqual(options[NativeChargeLimitPicker.nearest(72, in: options)], 70, "set by another program")
    }
}
