import XCTest

@MainActor
final class LaunchAndPanelTests: XCTestCase {
    func testOnlyACopyThatWasThereFirstWins() {
        let old = SingleInstance.Copy(pid: 900, launched: Date(timeIntervalSince1970: 100))
        let new = SingleInstance.Copy(pid: 500, launched: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(SingleInstance.isEarlier(old, than: new))
        XCTAssertFalse(SingleInstance.isEarlier(new, than: old), "two copies must not both quit")
        // Started straight from the binary, macOS has no launch date: the process number decides.
        XCTAssertTrue(SingleInstance.isEarlier(.init(pid: 5, launched: nil), than: new))
        XCTAssertFalse(SingleInstance.isEarlier(.init(pid: 700, launched: nil), than: new))
    }

    func testOnlyTheFormerNameMakesWay() {
        XCTAssertTrue(SingleInstance.hasFormerName(URL(fileURLWithPath: "/Applications/jMacosTweaker.app")))
        XCTAssertFalse(SingleInstance.hasFormerName(URL(fileURLWithPath: "/Applications/Gliese.app")))
        XCTAssertFalse(SingleInstance.hasFormerName(nil))
    }

    /// The new copy would see the old one and quit if it opened while the old one is still quitting.
    func testRelaunchingWaitsUntilTheOldCopyIsGone() throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: marker) }
        let old = try Process.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"])
        let script = HelperInstaller.relaunchScript(after: old.processIdentifier, opening: marker.path, with: "/usr/bin/touch")
        let relaunch = try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        old.waitUntilExit()
        relaunch.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    /// A click on the item closes its popover at mouse down; the item's action comes at mouse up, however much later.
    func testAClickHeldLongDoesNotOpenThePopoverAgain() {
        XCTAssertTrue(PanelController.closedByClick(pressedAt: 10, closedAt: 10.01))
        XCTAssertTrue(PanelController.closedByClick(pressedAt: 10.001, closedAt: 10))
        XCTAssertFalse(PanelController.closedByClick(pressedAt: 12, closedAt: 10), "closed before this click began")
        XCTAssertFalse(PanelController.closedByClick(pressedAt: nil, closedAt: 10), "not a click")
    }
}
