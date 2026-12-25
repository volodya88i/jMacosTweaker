import XCTest

/// The controller's decisions only. No status item is created here.
@MainActor
final class MenuBarControllerTests: XCTestCase {
    private func stored(_ defaults: MemoryDefaults, _ name: String) -> Int? {
        defaults.values[StatusItemPositions.key(name)] as? Int
    }

    func testPositionsSurviveWhileTheOrderIsTheSame() {
        let defaults = MemoryDefaults()
        let positions = StatusItemPositions(defaults: defaults)
        positions.orderWillBeUsed(["cpu", "memory", "gpu"])
        defaults.values[StatusItemPositions.key("cpu")] = 40
        positions.orderWillBeUsed(["cpu", "memory", "gpu", "disk"])
        XCTAssertEqual(stored(defaults, "cpu"), 40)
    }

    func testAnOrderChangedInTheAppClearsThem() {
        let defaults = MemoryDefaults()
        let positions = StatusItemPositions(defaults: defaults)
        positions.orderWillBeUsed(["cpu", "memory"])
        defaults.values[StatusItemPositions.key("cpu")] = 40
        defaults.values[StatusItemPositions.key("combined")] = 90
        positions.orderWillBeUsed(["memory", "cpu"])
        XCTAssertNil(stored(defaults, "cpu"))
        XCTAssertEqual(stored(defaults, "combined"), 90, "one item has no order to protect")
    }

    func testRemovingAnItemDoesNotLoseItsPosition() {
        let defaults = MemoryDefaults()
        let positions = StatusItemPositions(defaults: defaults)
        defaults.values[StatusItemPositions.key("combined")] = 90
        positions.keeping(["combined", "fallback"]) { defaults.values = [:] }   // as macOS does on removal
        XCTAssertEqual(stored(defaults, "combined"), 90)
    }

    func testOnlyTheItemsMacOSCouldNotFitAreNamed() {
        XCTAssertEqual(MenuBarController.unfit([([.cpu], true), ([.memory], false)]), [.memory])
        XCTAssertEqual(MenuBarController.unfit([([.cpu], false), ([.memory], false)]), [], "a hidden menu bar, not a full one")
        XCTAssertEqual(MenuBarController.unfit([([.memory, .cpu], false)]), [.cpu, .memory], "the combined item")
    }

    func testTheCombinedItemSaysWhatItShows() {
        func entry(_ module: Module, _ value: String) -> WidgetView.Entry {
            WidgetView.Entry(content: WidgetContent(module: module, value: value), style: .text, showsLabel: true, history: [])
        }
        XCTAssertEqual(MenuBarController.accessibilityValue([entry(.cpu, "42%")]), "42%")
        XCTAssertEqual(MenuBarController.accessibilityValue([entry(.cpu, "42%"), entry(.memory, "60%")]), "CPU 42%, Memory 60%")
    }
}
