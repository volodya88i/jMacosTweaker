import Foundation
import XCTest

@MainActor
final class SettingsTests: XCTestCase {
    func testSettingsSurviveARestart() {
        let defaults = MemoryDefaults()
        AppSettings(defaults: defaults).stored.highTemperatureAt = 88
        XCTAssertEqual(AppSettings(defaults: defaults).stored.highTemperatureAt, 88)
    }
}
