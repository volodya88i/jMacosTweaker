@testable import Core
import XCTest

private final class Preferences: PreferenceStoring, @unchecked Sendable {
    var values: [PreferenceKey: TweakValue] = [:]
    var refuses = false
    func value(_ key: PreferenceKey) -> TweakValue? { values[key] }
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool {
        guard !refuses else { return false }
        values[key] = value
        return true
    }
    func isManaged(_ key: PreferenceKey) -> Bool { false }
}

final class TweakUndoTests: XCTestCase {
    private let speed = TweakCatalog.all.first { $0.id == "keyboard.repeat-rate" }!
    private let dock = TweakCatalog.all.first { $0.id == "speed.dock-delay" }!

    func testUndoGivesBackWhatWasSetByHandToAKnownOption() {
        let store = Preferences()
        store.values = [speed.keys[0]: .int(2), speed.keys[1]: .int(15)]
        let before = store.values
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertTrue(TweakEngine.apply(2, of: speed, in: store, originals: &originals))
        XCTAssertEqual(TweakEngine.changed([speed], originals: originals), [speed])
        XCTAssertTrue(TweakEngine.undo(speed, in: store, originals: &originals))
        XCTAssertEqual(store.values, before)
        XCTAssertTrue(originals.isEmpty)
    }

    func testUndoKeepsTheOneKeyMovedByHand() {
        let store = Preferences()
        store.values = [speed.keys[0]: .int(2), speed.keys[1]: .int(25)]
        let before = store.values
        var originals: [PreferenceKey: TweakOriginal] = [:]
        TweakEngine.apply(1, of: speed, in: store, originals: &originals)
        TweakEngine.undo(speed, in: store, originals: &originals)
        XCTAssertEqual(store.values, before)
    }

    func testTurningASwitchOffRestoresExactly() {
        let store = Preferences()
        store.values = [dock.keys[0]: .int(0)]
        let before = store.values
        var originals: [PreferenceKey: TweakOriginal] = [:]
        TweakEngine.apply(1, of: dock, in: store, originals: &originals)
        TweakEngine.apply(0, of: dock, in: store, originals: &originals)
        XCTAssertEqual(store.values, before)
        XCTAssertTrue(originals.isEmpty)
    }

    func testDefaultOfAListDeletesAndCanStillBeUndone() {
        let store = Preferences()
        store.values = [speed.keys[0]: .int(6), speed.keys[1]: .int(25)]
        let before = store.values
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertTrue(TweakEngine.apply(0, of: speed, in: store, originals: &originals))
        XCTAssertTrue(store.values.isEmpty)
        XCTAssertEqual(TweakEngine.changed([speed], originals: originals), [speed])
        TweakEngine.undo(speed, in: store, originals: &originals)
        XCTAssertEqual(store.values, before)
    }

    func testARefusedUndoCanBeTriedAgain() {
        let store = Preferences()
        store.values = [speed.keys[0]: .int(6), speed.keys[1]: .int(25)]
        let before = store.values
        var originals: [PreferenceKey: TweakOriginal] = [:]
        TweakEngine.apply(1, of: speed, in: store, originals: &originals)
        store.refuses = true
        XCTAssertFalse(TweakEngine.undo(speed, in: store, originals: &originals))
        XCTAssertEqual(originals.count, 2)
        store.refuses = false
        XCTAssertTrue(TweakEngine.undo(speed, in: store, originals: &originals))
        XCTAssertEqual(store.values, before)
    }

    func testARefusedChangeLeavesNoRecord() {
        let store = Preferences()
        store.refuses = true
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertFalse(TweakEngine.apply(1, of: speed, in: store, originals: &originals))
        XCTAssertTrue(originals.isEmpty)
    }
}
