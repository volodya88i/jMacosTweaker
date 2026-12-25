import AppKit
import XCTest

@MainActor
final class TemperatureRulerTests: XCTestCase {
    private func ruler() -> TemperatureRulerView {
        let view = TemperatureRulerView()
        view.times = [0, 5, 10]
        view.series = [.init(title: "CPU", color: .red, values: [40, 50, 60]), .init(title: "GPU", color: .blue, values: [.nan, 41, 42])]
        return view
    }

    func testTheKeyboardStepsThroughTheSamples() {
        let view = ruler()
        view.step(-1)
        XCTAssertEqual(view.index, 2, "the first press shows the newest")
        view.step(-1)
        view.step(-1)
        view.step(-1)
        XCTAssertEqual(view.index, 0)
        view.step(1)
        XCTAssertEqual(view.index, 1)
    }

    /// A popover gives the focus to the first view that takes it, and the chart opened with a blue ring around it.
    func testItTakesTheFocusOnlyFromTheKeyboard() {
        XCTAssertNotEqual(NSApplication.shared.currentEvent?.type, .keyDown)
        XCTAssertFalse(ruler().acceptsFirstResponder)
    }

    func testItSaysWhatItShows() {
        let view = ruler()
        XCTAssertTrue(view.spokenValue.hasSuffix("CPU 60°, GPU 42°"), "the newest before any step: \(view.spokenValue)")
        view.step(-1)
        view.step(-1)
        view.step(-1)
        XCTAssertTrue(view.spokenValue.hasSuffix("CPU 40°, GPU –"), view.spokenValue)
        XCTAssertTrue(view.accessibilityPerformIncrement())
        XCTAssertEqual(view.accessibilityValue() as? String, view.spokenValue)
        XCTAssertNotNil(view.accessibilityLabel())
    }
}
