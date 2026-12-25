@testable import Core
import XCTest

final class EfficiencyCoreOwnerTests: XCTestCase {
    private let safari = "/Apps/Safari.app"
    private let paths: [pid_t: String] = [
        10: "/Apps/Safari.app/Contents/MacOS/Safari",
        11: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/WebContent",
        12: "/System/Library/Frameworks/WebKit.framework/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/WebContent",
        20: "/Apps/Mail.app/Contents/MacOS/Mail"
    ]

    func testProcessesAnAppIsResponsibleForBelongToIt() {
        let responsible: [pid_t: pid_t] = [10: 10, 11: 10, 12: 20, 20: 20]
        let found = EfficiencyCores.grouped([10, 11, 12, 20], into: [safari], path: { self.paths[$0] }, responsible: { responsible[$0] })
        XCTAssertEqual(found, [safari: [10, 11]])
    }

    func testWithoutThatAnswerOnlyTheBundleCounts() {
        let found = EfficiencyCores.grouped([10, 11, 20], into: [safari], path: { self.paths[$0] }, responsible: { _ in nil })
        XCTAssertEqual(found, [safari: [10]])
    }

    func testThisMacSaysWhoIsResponsible() {
        XCTAssertNotNil(EfficiencyCores.responsible(for: getpid()))
    }
}
