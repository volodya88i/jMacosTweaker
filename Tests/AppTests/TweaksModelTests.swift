import Core
import XCTest

private final class Preferences: PreferenceStoring, @unchecked Sendable {
    var values: [PreferenceKey: TweakValue] = [:]
    var refused: Set<PreferenceKey> = []
    /// What was saved as the record at the moment of each write.
    var recordAtWrite: () -> Bool = { true }
    var wroteUnrecorded = false
    func value(_ key: PreferenceKey) -> TweakValue? { values[key] }
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool {
        if !recordAtWrite() { wroteUnrecorded = true }
        guard !refused.contains(key) else { return false }
        values[key] = value
        return true
    }
    func isManaged(_ key: PreferenceKey) -> Bool { false }
}

@MainActor
private final class FakeFinder: FinderControlling {
    var running: Bool
    var quitsWhenAsked = true
    private(set) var opened = 0
    init(running: Bool) { self.running = running }
    var isRunning: Bool { running }
    func quit() { if quitsWhenAsked { running = false } }
    func open() async {
        opened += 1
        running = true
    }
}

/// Only tweaks without a restart of the Dock or the Finder, and a Finder of its own: nothing here touches the real ones.
@MainActor
final class TweaksModelTests: XCTestCase {
    private let scroll = TweakCatalog.all.first { $0.id == "speed.scroll" }!
    private let tips = TweakCatalog.all.first { $0.id == "speed.tooltips" }!

    private func model(_ store: Preferences, _ defaults: MemoryDefaults = MemoryDefaults(), finder: FakeFinder = FakeFinder(running: true)) -> TweaksModel {
        let settings = AppSettings(defaults: MemoryDefaults())
        let control = ControlModel(settings: settings, store: MonitorStore(readers: HardwareReaders()))
        return TweaksModel(control: control, defaults: defaults, store: store, finder: finder, finderPatience: .milliseconds(200))
    }

    func testTheRecordIsSavedBeforeTheChange() {
        let store = Preferences(), defaults = MemoryDefaults()
        store.recordAtWrite = { defaults.data(forKey: "tweaks.originals") != nil }
        let model = model(store, defaults)
        model.choose(1, for: scroll)
        XCTAssertFalse(store.wroteUnrecorded)
        XCTAssertEqual(model.changed, [scroll])
    }

    func testUndoAllNamesWhatFailedAndKeepsItListed() {
        let store = Preferences()
        let model = model(store)
        model.choose(1, for: scroll)
        model.choose(1, for: tips)
        store.refused = [scroll.keys[0]]
        model.undoAll()
        XCTAssertNil(store.values[tips.keys[0]])
        XCTAssertNotNil(store.values[scroll.keys[0]])
        XCTAssertEqual(model.changed, [scroll])
        XCTAssertTrue(model.notice?.contains(scroll.title) ?? false, model.notice ?? "no notice")
        XCTAssertFalse(model.notice?.contains(tips.title) ?? true)
    }

    private func finished(_ model: TweaksModel) async {
        for _ in 0..<100 where model.running != nil { try? await Task.sleep(for: .milliseconds(20)) }
    }

    func testAFinderThatWasNotRunningIsOpened() async {
        let finder = FakeFinder(running: false)
        let model = model(Preferences(), finder: finder)
        model.run(.restartFinder)
        await finished(model)
        XCTAssertEqual(finder.opened, 1)
        XCTAssertEqual(model.finished, .restartFinder)
    }

    func testASlowFinderIsOpenedOnceItHasQuit() async {
        let finder = FakeFinder(running: true)
        finder.quitsWhenAsked = false
        let model = model(Preferences(), finder: finder)
        model.run(.restartFinder)
        await finished(model)
        XCTAssertEqual(finder.opened, 0)
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.finished)
        finder.running = false
        for _ in 0..<100 where finder.opened == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(finder.opened, 1)
    }

    func testTheInfoListsEveryOptionOfAList() {
        let speed = TweakCatalog.all.first { $0.id == "keyboard.repeat-rate" }!
        let sections = speed.commandSections
        XCTAssertEqual(sections.map(\.title), ["Fast", "Fastest"])
        XCTAssertEqual(sections[0].commands.first, "defaults write NSGlobalDomain KeyRepeat -int 2")
        XCTAssertEqual(scroll.commandSections.map(\.title), ["Turn on"])
    }
}
