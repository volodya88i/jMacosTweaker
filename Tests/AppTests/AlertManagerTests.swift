import Core
import UserNotifications
import XCTest

@MainActor
private final class FakeNotifier: Notifying {
    private(set) var posted: [String] = []
    private(set) var titles: [String] = []
    func requestPermission() {}
    func post(id: String, title: String, body: String) {
        posted.append(id)
        titles.append(title)
    }
}

@MainActor
final class AlertManagerTests: XCTestCase {
    private let store = MonitorStore(readers: HardwareReaders())
    private let notifier = FakeNotifier()

    private func alerts() -> AlertManager {
        let settings = AppSettings(defaults: MemoryDefaults())
        settings.stored.notifyChargeLimit = true
        let alerts = AlertManager(settings: settings, store: store, notifier: notifier)
        alerts.chargeLimit = { 80 }
        return alerts
    }

    private func battery(_ alerts: AlertManager, _ percent: Int, _ state: BatteryState) {
        store.battery.apply(BatterySnapshot(
            percent: percent, state: state, externalConnected: state != .discharging, fullyCharged: false, minutesToEmpty: nil,
            minutesToFull: nil, cycleCount: nil, designCapacity: nil, fullChargeCapacity: nil, voltage: nil, amperage: nil,
            temperature: nil, adapter: nil, flow: .onBattery(systemWatts: 10)
        ))
        alerts.evaluate()
    }

    func testAHighTemperatureNamesTheCause() {
        let settings = AppSettings(defaults: MemoryDefaults())
        settings.stored.notifyHighTemperature = true
        let alerts = AlertManager(settings: settings, store: store, notifier: notifier)
        alerts.explanation = { ("Hot because of Photos", "14 W for 6 min") }
        var batch = SampleBatch()
        batch.temperatureSummary = TemperatureSummary(cpuHottest: 104, cpuAverage: 90, gpu: nil, ssd: nil, battery: nil)
        store.apply(batch)
        alerts.evaluate()
        alerts.evaluate()
        XCTAssertEqual(notifier.titles, ["Hot because of Photos"])
    }

    /// An optional delegate method with a signature that is slightly off is silently never called.
    func testMacOSCanAskWhetherToShowABanner() {
        let selector = #selector(UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:))
        XCTAssertTrue(SystemNotifier.instancesRespond(to: selector))
    }

    func testTheLimitIsAnnouncedOnce() {
        let alerts = alerts()
        battery(alerts, 79, .charging)
        battery(alerts, 80, .notCharging)
        battery(alerts, 80, .notCharging)
        battery(alerts, 79, .charging)
        battery(alerts, 80, .notCharging)
        XCTAssertEqual(notifier.posted, ["chargeLimit"])
    }

    func testItIsArmedAgainTwoPointsBelow() {
        let alerts = alerts()
        for (percent, state): (Int, BatteryState) in [(79, .charging), (80, .charging), (78, .discharging), (79, .charging), (80, .charging)] {
            battery(alerts, percent, state)
        }
        XCTAssertEqual(notifier.posted.count, 2)
    }

    func testALevelNotReachedByChargingIsNotAnnounced() {
        let alerts = alerts()
        battery(alerts, 80, .notCharging)   // already there at launch
        battery(alerts, 80, .notCharging)
        battery(alerts, 90, .discharging)
        battery(alerts, 80, .discharging)
        XCTAssertEqual(notifier.posted, [])
    }
}
