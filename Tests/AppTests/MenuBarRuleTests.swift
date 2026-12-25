import Core
import XCTest

@MainActor
final class MenuBarRuleTests: XCTestCase {
    private func shown(_ rule: VisibilityRule, _ module: Module, _ raw: Double, wasVisible: Bool, after seconds: TimeInterval? = 60) -> Bool {
        WidgetEvaluator.isVisible(rule: rule, module: module, raw: raw, battery: nil, wasVisible: wasVisible, onScreenFor: seconds)
    }

    func testAnItemAboveASmallLimitHidesAgain() {
        XCTAssertTrue(shown(.above(1), .network, 5, wasVisible: false))
        XCTAssertFalse(shown(.above(1), .network, 0, wasVisible: true))
        XCTAssertFalse(shown(.above(2), .disk, 0, wasVisible: true))
        XCTAssertTrue(shown(.above(1), .network, 0.95, wasVisible: true), "within the margin")
    }

    func testAFanItemDoesNotFlapAroundItsLimit() {
        var visible = false, changes = 0
        for rpm in [2500.0, 2490, 2503, 2488, 2510, 2495, 2501, 2480] {
            let next = shown(.above(2500), .fans, rpm, wasVisible: visible)
            if next != visible { changes += 1 }
            visible = next
        }
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(shown(.above(2500), .fans, 2200, wasVisible: true))
    }

    func testAnItemStaysForTenSeconds() {
        XCTAssertTrue(shown(.above(80), .cpu, 3, wasVisible: true, after: 4))
        XCTAssertFalse(shown(.above(80), .cpu, 3, wasVisible: true, after: 11))
        XCTAssertFalse(shown(.above(80), .cpu, 3, wasVisible: false, after: nil))
    }

    func testBelowALimitUsesTheSameMargin() {
        XCTAssertTrue(shown(.below(20), .battery, 21, wasVisible: true))
        XCTAssertFalse(shown(.below(20), .battery, 25, wasVisible: true))
        XCTAssertFalse(shown(.below(0), .power, 1.5, wasVisible: true))
    }

    private func store(seen: TimeInterval) -> (MonitorStore, SensorID, SensorID) {
        let store = MonitorStore(readers: HardwareReaders())
        let pinned = SensorID.smc("Tp1a"), other = SensorID.smc("Tg05")
        store.sensors.replaceCatalog([SensorDescriptor(id: pinned, name: "P", group: .cpuPerformance, kind: .temperature),
                                      SensorDescriptor(id: other, name: "G", group: .gpu, kind: .temperature)])
        store.sensors.apply(readings: [SensorReading(id: pinned, value: 78)], now: seen)
        return (store, pinned, other)
    }

    private func value(_ store: MonitorStore, pinned: SensorID) -> String {
        var config = WidgetConfig.standard(.temperature)
        config.pinnedSensor = pinned
        return WidgetEvaluator.content(for: config, store: store, unit: .celsius).value
    }

    func testASilentPinnedSensorShowsADash() {
        let now = ProcessInfo.processInfo.systemUptime
        let (fresh, pinned, _) = store(seen: now)
        XCTAssertEqual(value(fresh, pinned: pinned), "78°")
        let (silent, _, _) = store(seen: now - 3600)
        XCTAssertEqual(value(silent, pinned: pinned), "–")
    }

    func testAPinnedSensorNotSeenYetNeverShowsAnotherOne() {
        let (store, _, other) = store(seen: ProcessInfo.processInfo.systemUptime)
        store.apply(batch(hottest: other))
        XCTAssertEqual(value(store, pinned: other), "–")
    }

    private func batch(hottest: SensorID) -> SampleBatch {
        var batch = SampleBatch()
        batch.temperatureSummary = TemperatureSummary.make(readings: [SensorReading(id: hottest, value: 91)]) { _ in .gpu }
        return batch
    }
}
