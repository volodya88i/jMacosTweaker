@testable import Core
import XCTest

final class HistoryTests: XCTestCase {
    private let photos = AppIdentity(id: "/System/Applications/Photos.app", name: "Photos")
    private let xcode = AppIdentity(id: "/Applications/Xcode.app", name: "Xcode")
    private let base = 29_000_000

    private func date(_ minute: Int) -> Date { Date(timeIntervalSince1970: Double(minute) * 60) }

    func testAMinuteIsAveraged() throws {
        var recorder = HistoryRecorder()
        func look(_ temperature: Double, _ watts: Double) -> HeatLook {
            HeatLook(time: 0, hottest: temperature, fanShare: 0.5, fanRPM: 3000, usage: AppUsageSnapshot(apps: [AppUsage(app: photos, watts: watts, cpu: 1), AppUsage(app: xcode, watts: 0.01, cpu: 0)], seconds: 10), totalWatts: 20)
        }
        XCTAssertNil(recorder.add(look(80, 10), level: .busy, battery: 0.7, onAdapter: false, at: date(base)))
        XCTAssertNil(recorder.add(look(90, 20), level: .warm, battery: nil, onAdapter: nil, at: date(base).addingTimeInterval(30)))
        let minute = try XCTUnwrap(recorder.add(look(50, 1), level: .calm, battery: 0.69, onAdapter: false, at: date(base + 1)))
        XCTAssertEqual(minute.minute, base)
        XCTAssertEqual(minute.hottest, 85)
        XCTAssertEqual(minute.peak, 90)
        XCTAssertEqual(minute.level, .warm)
        XCTAssertEqual(minute.battery, 0.7)
        XCTAssertEqual(minute.apps, [HistoryApp(app: photos, watts: 15, cpu: 1)], "an app that did nothing is not written down")
        XCTAssertEqual(recorder.flush()?.hottest, 50)
        XCTAssertNil(recorder.flush())
    }

    func testPointsCarryTheMainApp() async throws {
        let store = try HistoryStore(url: nil)
        for offset in 0..<10 {
            await store.add(HistoryMinute(
                minute: base + offset, hottest: 60 + Double(offset), peak: 70 + Double(offset), fanShare: 0.1, fanRPM: 2300, watts: 30, level: offset == 7 ? .hot : .calm,
                apps: [HistoryApp(app: photos, watts: offset < 5 ? 10 : 1, cpu: 1), HistoryApp(app: xcode, watts: 4, cpu: 2)]
            ))
        }
        let points = await store.points(from: date(base), to: date(base + 10), step: 5)
        XCTAssertEqual(points.map(\.minutes), [5, 5])
        XCTAssertEqual(points[0].main, HistoryApp(app: photos, watts: 10, cpu: 1))
        XCTAssertEqual(points[1].main?.app, xcode)
        XCTAssertEqual(points[1].hottest, 67)
        XCTAssertEqual(points[1].lowest, 65)
        XCTAssertEqual(points[1].peak, 79)
        XCTAssertEqual(points[1].level, .hot)
        let totals = await store.totals(from: date(base), to: date(base + 10))
        XCTAssertEqual(totals.apps.map(\.app), [photos, xcode])
        XCTAssertEqual(totals.apps[0].wattHours ?? 0, 55 / 60, accuracy: 1e-9)
        XCTAssertEqual(totals.wattHours ?? 0, 5, accuracy: 1e-9)
    }

    func testGapsHaveNoPoints() async throws {
        let store = try HistoryStore(url: nil)
        await store.add(HistoryMinute(minute: base, hottest: 50))
        await store.add(HistoryMinute(minute: base + 30, hottest: 60))
        let points = await store.points(from: date(base), to: date(base + 40), step: 1)
        XCTAssertEqual(points.map(\.start), [date(base), date(base + 30)])
    }

    func testForgettingRemovesNamesToo() async throws {
        let store = try HistoryStore(url: nil)
        await store.add(HistoryMinute(minute: base, hottest: 50, apps: [HistoryApp(app: photos, watts: 5, cpu: 1)]))
        await store.add(HistoryMinute(minute: base + 100, hottest: 50, apps: [HistoryApp(app: xcode, watts: 5, cpu: 1)]))
        await store.add(HistoryEvent(time: date(base), kind: .sleep))
        await store.add(HistoryEvent(time: date(base + 100), kind: .fanMode, detail: "Max"))
        await store.forget(before: date(base + 50))
        let totals = await store.totals(from: date(0), to: date(base + 200))
        XCTAssertEqual(totals.apps.map(\.app), [xcode])
        let events = await store.events(from: date(0), to: date(base + 200))
        XCTAssertEqual(events, [HistoryEvent(time: date(base + 100), kind: .fanMode, detail: "Max")])
        await store.deleteAll()
        let first = await store.firstRecord()
        XCTAssertNil(first)
    }

    func testTheFileIsPrivateAndADamagedOneIsSetAside() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.sqlite")
        var store: HistoryStore? = try HistoryStore(url: url)
        await store?.add(HistoryMinute(minute: base, hottest: 50, apps: [HistoryApp(app: photos, watts: 5, cpu: 1)]))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        store = nil
        let again = try HistoryStore(url: url)
        let first = await again.firstRecord()
        XCTAssertEqual(first, date(base))

        let broken = folder.appendingPathComponent("broken.sqlite")
        try Data(repeating: 7, count: 5000).write(to: broken)
        let fresh = try HistoryStore(url: broken)
        await fresh.add(HistoryMinute(minute: base, hottest: 50))
        let recovered = await fresh.firstRecord()
        XCTAssertEqual(recovered, date(base))
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.path + ".unreadable"))
    }

    func testDeletedNamesAreGoneFromTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("history.sqlite")
        let store = try HistoryStore(url: url)
        let secret = AppIdentity(id: "/Applications/VerySecretName.app", name: "VerySecretName")
        for offset in 0..<50 { await store.add(HistoryMinute(minute: base + offset, hottest: 50, apps: [HistoryApp(app: secret, watts: 5, cpu: 1)])) }
        await store.deleteAll()
        for suffix in ["", "-wal"] {
            let data = (try? Data(contentsOf: URL(fileURLWithPath: url.path + suffix))) ?? Data()
            XCTAssertNil(data.range(of: Data("VerySecretName".utf8)), "history.sqlite\(suffix)")
        }
    }
}

final class HistoryLayoutTests: XCTestCase {
    private let photos = AppIdentity(id: "/System/Applications/Photos.app", name: "Photos")
    private let mail = AppIdentity(id: "/System/Applications/Mail.app", name: "Mail")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func point(_ minute: Int, _ app: AppIdentity? = nil, _ watts: Double = 5, level: HeatLevel = .calm) -> HistoryPoint {
        HistoryPoint(
            start: start.addingTimeInterval(Double(minute) * 60), minutes: 1, hottest: 50, lowest: 50, peak: 50, fanShare: nil, fanRPM: nil, watts: nil, battery: nil,
            level: level, main: app.map { HistoryApp(app: $0, watts: watts, cpu: 1) }
        )
    }

    func testBlocksNeverGetNarrowerThanACell() {
        // The main app changes every minute. Six cells of ten minutes must still give at most six blocks.
        let points = (0..<60).map { point($0, $0 % 3 == 0 ? mail : photos, level: $0 == 55 ? .hot : .calm) }
        let blocks = HistoryLayout.blocks(points, from: start, to: start.addingTimeInterval(3600), cells: 6)
        XCTAssertEqual(blocks.map(\.app), [photos])
        XCTAssertEqual(blocks.first?.start, start)
        XCTAssertEqual(blocks.first?.end, start.addingTimeInterval(3600))
        XCTAssertEqual(blocks.first?.level, .hot)
    }

    func testQuietStretchesAndHolesSplitBlocks() {
        let points = (0..<10).map { point($0, photos) } + (10..<20).map { point($0, photos, 0.4) } + (30..<40).map { point($0, photos) }
        let blocks = HistoryLayout.blocks(points, from: start, to: start.addingTimeInterval(3600), cells: 6)
        XCTAssertEqual(blocks.map { Int($0.start.timeIntervalSince(start) / 60) }, [0, 30])
    }

    func testAMissedMinuteIsNoHole() {
        XCTAssertEqual(HistoryLayout.runs([0, 1, 3, 4, 7].map { point($0) }, step: 1).count, 1)
        XCTAssertEqual(HistoryLayout.runs([0, 1, 6].map { point($0) }, step: 1).count, 2)
    }

    func testGapsKnowSleep() {
        let points = [0, 1, 2, 30, 31, 50, 51].map { point($0) }
        let events = [HistoryEvent(time: start.addingTimeInterval(3 * 60 + 10), kind: .sleep)]
        XCTAssertEqual(HistoryLayout.runs(points, step: 1).map(\.count), [3, 2, 2])
        let gaps = HistoryLayout.gaps(points, events: events, step: 1, until: start.addingTimeInterval(53 * 60))
        XCTAssertEqual(gaps.map(\.isSleep), [true, false])
        XCTAssertEqual(gaps.first?.end, points[3].start)
        let stopped = HistoryLayout.gaps(points, events: [], step: 1, until: start.addingTimeInterval(120 * 60))
        XCTAssertEqual(stopped.count, 3, "nothing recorded lately is a hole too")
    }
}
