import Core
import XCTest

@MainActor
final class InsightModelTests: XCTestCase {
    private let photos = AppIdentity(id: "/System/Applications/Photos.app", name: "Photos")
    private let mail = AppIdentity(id: "/System/Applications/Mail.app", name: "Mail")

    private func answer(_ cause: HeatCause, _ level: HeatLevel, watts: Double? = nil, duration: TimeInterval = 0, hottest: Double? = 96, rpm: Double? = nil, detail: String? = nil) -> HeatAnswer {
        HeatAnswer(level: level, cause: cause, watts: watts, duration: duration, hottest: hottest, fanRPM: rpm, detail: detail)
    }

    func testSentences() {
        XCTAssertEqual(HeatText.title(answer(.none, .calm)), "All quiet")
        XCTAssertEqual(HeatText.title(answer(.app(photos), .busy)), "Photos is busy")
        XCTAssertEqual(HeatText.title(answer(.app(photos), .warm)), "Warm because of Photos")
        XCTAssertEqual(HeatText.title(answer(.apps(photos, mail), .hot)), "Hot because of Photos and Mail")
        XCTAssertEqual(HeatText.title(answer(.system(.indexing), .warm)), "Warm because macOS is indexing files")
        XCTAssertEqual(HeatText.title(answer(.charging, .warm)), "Warm because it is charging")
        XCTAssertEqual(HeatText.title(answer(.fansByChoice, .calm), fanMode: "Max"), "Loud because fans are set to Max")
        XCTAssertEqual(HeatText.title(answer(.unclear, .hot)), "Hot, and no single app stands out")
    }

    func testReasons() {
        let photosReason = HeatText.reason(answer(.app(photos), .hot, watts: 14, duration: 400, rpm: 4200), unit: .celsius)
        XCTAssertTrue(photosReason.hasPrefix("14 W for 6 min, fans at "), photosReason)
        XCTAssertEqual(HeatText.reason(answer(.app(photos), .warm, watts: 14, detail: "node"), unit: .celsius), "14 W, mostly node, 96°")
        XCTAssertEqual(HeatText.reason(answer(.charging, .warm, watts: 62), unit: .celsius), "62 W go into the battery, 96°")
        XCTAssertEqual(HeatText.reason(answer(.measuring, .warm), unit: .celsius), "Measuring which app it is…")
    }

    private let settings = AppSettings(defaults: MemoryDefaults())

    private func model(days: Int = 30) -> (InsightModel, MonitorStore) {
        settings.stored.historyDays = days
        let store = MonitorStore(readers: HardwareReaders())
        return (InsightModel(settings: settings, monitor: store, control: ControlModel(settings: settings, store: store), historyFile: nil), store)
    }

    private func batch(_ watts: Double) -> SampleBatch {
        var batch = SampleBatch()
        batch.usage = AppUsageSnapshot(apps: [AppUsage(app: photos, watts: watts, cpu: watts / 3)], gpuWatts: nil, seconds: 10)
        return batch
    }

    func testTheListIsAnAverageAndLeavesOutIdleApps() {
        let (model, _) = model()
        XCTAssertFalse(model.hasUsage)
        model.apply(batch(6))
        model.apply(batch(12))
        XCTAssertEqual(model.apps.first?.watts ?? 0, 9, accuracy: 1e-9)
        let (idle, _) = self.model()
        idle.apply(batch(0.01))
        XCTAssertTrue(idle.hasUsage)
        XCTAssertEqual(idle.apps, [])
    }

    func testTheLastMinuteIsWrittenWhileQuitting() async {
        let (model, _) = model()
        model.apply(batch(6))
        await model.willQuit()
        let points = await model.store?.points(from: Date().addingTimeInterval(-300), to: Date().addingTimeInterval(60), step: 1) ?? []
        XCTAssertEqual(points.first?.main?.app, photos)
        let events = await model.store?.events(from: Date().addingTimeInterval(-300), to: Date().addingTimeInterval(60)) ?? []
        XCTAssertEqual(events.map(\.kind), [.stopped])
    }

    func testNothingIsKeptWithTheHistoryOff() async {
        let (model, _) = model(days: 0)
        model.apply(batch(6))
        await model.willQuit()
        let first = await model.store?.firstRecord()
        XCTAssertNil(first)
        XCTAssertEqual(model.apps.count, 1, "the answer still works")
    }

    func testAWrongPickDoesNotDeleteTheHistoryAtOnce() async throws {
        let (model, _) = model()
        model.settingsChanged()
        try await Task.sleep(for: .milliseconds(50))
        let store = try XCTUnwrap(model.store)
        await store.add(HistoryEvent(time: Date().addingTimeInterval(-86400 * 10), kind: .wake))
        for days in [1, 0] {
            settings.stored.historyDays = days
            model.settingsChanged()
            model.apply(batch(6))
        }
        try await Task.sleep(for: .milliseconds(100))
        let events = await store.events(from: .distantPast, to: Date())
        XCTAssertEqual(events.map(\.kind), [.wake])
    }

    func testAppsThatMustNotBeQuitAreNotOffered() {
        XCTAssertNil(InsightModel.quittable(AppIdentity(id: "/System/Library/CoreServices/Finder.app", name: "Finder")))
        XCTAssertNil(InsightModel.quittable(AppIdentity(id: "node", name: "node")))
        XCTAssertNil(InsightModel.quittable(AppIdentity(id: Bundle.main.bundlePath, name: "This app")))
    }
}
