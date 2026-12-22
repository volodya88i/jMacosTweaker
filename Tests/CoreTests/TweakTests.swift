import Foundation
import Shared
import XCTest
@testable import Core

private final class MemoryPreferences: PreferenceStoring, @unchecked Sendable {
    var values: [PreferenceKey: TweakValue] = [:]
    var managed: Set<PreferenceKey> = []
    var refuses = false

    func value(_ key: PreferenceKey) -> TweakValue? { values[key] }
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool {
        guard !refuses else { return false }
        values[key] = value
        return true
    }
    func isManaged(_ key: PreferenceKey) -> Bool { managed.contains(key) }
}

final class TweakEngineTests: XCTestCase {
    private let toggle = Tweak("t", .dock, "x", "T", "D", .now, on: [(PreferenceKey("d", "a"), .bool(true)), (PreferenceKey("d", "b"), .double(0))])
    private let choice = Tweak("c", .keyboard, "x", "C", "D", .now, keys: [PreferenceKey("d", "rate")],
                               options: [TweakOption("Fast", [.int(2)]), TweakOption("Fastest", [.int(1)])])
    private let a = PreferenceKey("d", "a"), b = PreferenceKey("d", "b"), rate = PreferenceKey("d", "rate")

    func testUndoGivesBackExactlyWhatWasThere() {
        let store = MemoryPreferences()
        store.values[b] = .double(0.7)
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertEqual(TweakEngine.selection(of: toggle, in: store), .option(0))
        XCTAssertTrue(TweakEngine.apply(1, of: toggle, in: store, originals: &originals))
        XCTAssertEqual(TweakEngine.selection(of: toggle, in: store), .option(1))
        XCTAssertEqual(TweakEngine.changed([toggle, choice], originals: originals), [toggle])
        XCTAssertTrue(TweakEngine.apply(0, of: toggle, in: store, originals: &originals))
        XCTAssertEqual(store.values, [b: .double(0.7)], "the unset key is unset again and the old value is back")
        XCTAssertTrue(originals.isEmpty)
    }

    func testChangingBetweenOptionsKeepsTheFirstOriginal() {
        let store = MemoryPreferences()
        store.values[rate] = .int(6)
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertEqual(TweakEngine.selection(of: choice, in: store), .custom)
        TweakEngine.apply(1, of: choice, in: store, originals: &originals)
        TweakEngine.apply(2, of: choice, in: store, originals: &originals)
        TweakEngine.apply(0, of: choice, in: store, originals: &originals)
        XCTAssertEqual(store.values[rate], .int(6))
    }

    func testSomethingAlreadySetByHandGoesBackToTheDefault() {
        let store = MemoryPreferences()
        store.values = [a: .string("YES"), b: .int(0)]
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertEqual(TweakEngine.selection(of: toggle, in: store), .option(1), "YES and 0 mean the same as true and 0.0")
        TweakEngine.apply(1, of: toggle, in: store, originals: &originals)
        XCTAssertTrue(originals.isEmpty, "it is not listed as changed here")
        TweakEngine.apply(0, of: toggle, in: store, originals: &originals)
        XCTAssertTrue(store.values.isEmpty)
    }

    func testManagedAndRefusedSettingsAreReported() {
        let store = MemoryPreferences()
        store.managed = [b]
        var originals: [PreferenceKey: TweakOriginal] = [:]
        XCTAssertEqual(TweakEngine.selection(of: toggle, in: store), .managed)
        XCTAssertFalse(TweakEngine.apply(1, of: toggle, in: store, originals: &originals))
        XCTAssertTrue(store.values.isEmpty)
        store.managed = []
        store.refuses = true
        XCTAssertFalse(TweakEngine.apply(1, of: toggle, in: store, originals: &originals))
    }

    func testOriginalsOfAnyTypeSurviveSaving() throws {
        let list = try XCTUnwrap(TweakValue(propertyList: ["x", "y"]))
        let originals = [a: TweakOriginal(value: list), b: TweakOriginal(value: nil)]
        let decoded = try JSONDecoder().decode([PreferenceKey: TweakOriginal].self, from: JSONEncoder().encode(originals))
        XCTAssertEqual(decoded, originals)
        XCTAssertEqual(decoded[a]?.value?.propertyList as? [String], ["x", "y"])
    }

    /// The real preference service, on a domain of its own that is removed again.
    func testRoundTripThroughRealPreferences() {
        let store = SystemPreferences()
        // One fixed name: the preference service leaves an empty file behind for every domain it has seen.
        let domain = "com.jmacostweaker.tests"
        addTeardownBlock {
            let folder = NSHomeDirectory() + "/Library/Preferences"
            for path in [folder, folder + "/ByHost"] {
                for file in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] where file.hasPrefix(domain + ".") {
                    try? FileManager.default.removeItem(atPath: path + "/" + file)
                }
            }
        }
        for host in [false, true] {
            let keys = ["b", "i", "d", "s"].map { PreferenceKey(domain, $0, currentHost: host) }
            let values: [TweakValue] = [.bool(false), .int(6), .double(0.25), .string("SCcf")]
            for (key, value) in zip(keys, values) {
                XCTAssertNil(store.value(key))
                XCTAssertTrue(store.set(key, to: value))
                XCTAssertEqual(store.value(key), value, "the type survives too")
                XCTAssertTrue(store.set(key, to: nil))
                XCTAssertNil(store.value(key))
                XCTAssertFalse(store.isManaged(key))
            }
        }
    }
}

final class TweakCatalogTests: XCTestCase {
    func testCatalogIsConsistent() {
        let all = TweakCatalog.all
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "unique ids")
        let keys = all.flatMap(\.keys)
        XCTAssertEqual(Set(keys).count, keys.count, "no two tweaks fight over one key")
        for tweak in all {
            XCTAssertGreaterThanOrEqual(tweak.options.count, 2, tweak.id)
            XCTAssertTrue(tweak.options[0].values.allSatisfy { $0 == nil }, "the first option is the default: \(tweak.id)")
            for option in tweak.options { XCTAssertEqual(option.values.count, tweak.keys.count, tweak.id) }
        }
        for category in TweakCategory.allCases { XCTAssertFalse(TweakCatalog.inCategory(category).isEmpty) }
    }

    func testCommandsMatchDefaultsSyntax() {
        XCTAssertEqual(PreferenceKey("com.apple.dock", "static-only").command(.bool(true)), "defaults write com.apple.dock static-only -bool true")
        XCTAssertEqual(PreferenceKey(PreferenceKey.global, "NSStatusItemSpacing", currentHost: true).command(.int(6)),
                       "defaults -currentHost write NSGlobalDomain NSStatusItemSpacing -int 6")
        XCTAssertEqual(PreferenceKey("com.apple.dock", "static-only").command(nil), "defaults delete com.apple.dock static-only")
    }
}

final class SudoTouchIDTests: XCTestCase {
    private var file = ""

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appendingPathComponent("sudo_local").path
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    private func run(_ script: String) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", script, "test", file]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private var contents: String? { try? String(contentsOfFile: file, encoding: .utf8) }

    func testTurnsOnAndOffLeavingNothingBehind() throws {
        XCTAssertFalse(SudoTouchID.isEnabled(contents: contents))
        XCTAssertEqual(try run(SudoTouchID.enableScript), 0)
        XCTAssertTrue(SudoTouchID.isEnabled(contents: contents))
        XCTAssertEqual(try run(SudoTouchID.disableScript), 0)
        XCTAssertNil(contents)
        XCTAssertEqual(try run(SudoTouchID.disableScript), 0, "off twice is fine")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: (file as NSString).deletingLastPathComponent), [])
    }

    func testKeepsOtherLinesOfAnExistingFile() throws {
        let other = "# mine\nauth       sufficient     pam_smartcard.so\n#auth       sufficient     pam_tid.so\n"
        try other.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(SudoTouchID.isEnabled(contents: contents), "a commented line is not active")
        XCTAssertEqual(try run(SudoTouchID.enableScript), 0)
        XCTAssertTrue(SudoTouchID.isEnabled(contents: contents))
        XCTAssertEqual(try run(SudoTouchID.disableScript), 0)
        XCTAssertEqual(contents, other)
    }

    /// The file Terminal opens, with `sudo` taken out, does the same thing and removes itself.
    func testTerminalScriptWorksAndCleansUp() throws {
        for enable in [true, false] {
            let command = (file as NSString).deletingLastPathComponent + "/run.command"
            let script = SudoTouchID.terminalScript(enable: enable, path: file)
            XCTAssertEqual(script.components(separatedBy: "if sudo /bin/bash").count, 2)
            try script.replacingOccurrences(of: "if sudo /bin/bash", with: "if /bin/bash")
                .replacingOccurrences(of: "\nclear\n", with: "\n").write(toFile: command, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [command]
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(SudoTouchID.isEnabled(contents: contents), enable)
            XCTAssertFalse(FileManager.default.fileExists(atPath: command))
        }
    }

    func testRefusesALink() throws {
        try FileManager.default.createSymbolicLink(atPath: file, withDestinationPath: "/tmp/elsewhere")
        XCTAssertNotEqual(try run(SudoTouchID.enableScript), 0)
    }
}

final class EnergyControlTests: XCTestCase {
    /// As printed on Mac16,8 with macOS 27.3, shortened.
    private let custom = "Battery Power:\n Sleep On Power Button 1\n powermode            1\n sleep                1\nAC Power:\n powermode            0\n"

    func testParsesBothSources() {
        let state = EnergyControl.parse(custom: custom, capabilities: " lowpowermode\n highpowermode\n")
        XCTAssertEqual(state.modes, [.battery: .lowPower, .adapter: .automatic])
        XCTAssertTrue(state.supportsHighPower)
        XCTAssertFalse(EnergyControl.parse(custom: "", capabilities: "").isSupported)
    }

    func testAppliesOnlyWhatTheMacHasAndReadsItBack() {
        var mode = "0", calls: [[String]] = [], obeys = true
        func run(_ arguments: [String]) -> String? {
            if arguments == ["-g", "custom"] { return "Battery Power:\n lowpowermode \(mode)\n" }
            if arguments == ["-g", "cap"] { return " lowpowermode\n" }
            calls.append(arguments)
            if obeys { mode = arguments[2] }
            return ""
        }
        XCTAssertNil(EnergyControl.apply(EnergyRequest(source: .battery, mode: .lowPower), run: run))
        XCTAssertEqual(calls, [["-b", "lowpowermode", "1"]])
        XCTAssertNotNil(EnergyControl.apply(EnergyRequest(source: .battery, mode: .highPower), run: run), "no such mode here")
        XCTAssertNotNil(EnergyControl.apply(EnergyRequest(source: .adapter, mode: .lowPower), run: run), "no such source here")
        XCTAssertEqual(calls.count, 1)
        obeys = false
        XCTAssertNotNil(EnergyControl.apply(EnergyRequest(source: .battery, mode: .automatic), run: run), "a silent failure is caught")
    }
}

final class ProcessNameTests: XCTestCase {
    func testCutNamesAreCompleted() {
        let path = "/Applications/Google Chrome.app/Contents/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(ProcessMath.fullName(short: "Google Chrome Helper (Renderer", path: path), "Google Chrome Helper (Renderer)")
        XCTAssertEqual(ProcessMath.fullName(short: "renamed by the process itself..", path: path), "renamed by the process itself..")
    }

    func testOnlyShownRowsAreNamed() {
        let all = (1...50).map { ProcessUsage(pid: Int32($0), name: "", cpu: Double($0), memory: UInt64($0)) }
        var asked: [Int32] = []
        let top = ProcessSnapshot.top(all, count: 5).named { asked.append($0); return "p\($0)" }
        XCTAssertEqual(asked.count, 5, "the same five rows lead both lists")
        XCTAssertEqual(top.byCPU.first?.name, "p50")
    }
}

final class DockGapTests: XCTestCase {
    func testGapsAreAddedAndRemovedWithoutTouchingApps() throws {
        let store = MemoryPreferences()
        DockGaps.add(small: true, in: store)
        XCTAssertTrue(store.values.isEmpty, "a list that cannot be read is never replaced")
        let app: [String: Any] = ["tile-type": "file-tile", "GUID": 7, "tile-data": ["book": Data([1, 2]), "file-label": "Mail"]]
        store.values[DockGaps.list] = TweakValue(propertyList: [app])
        DockGaps.add(small: true, in: store)
        DockGaps.add(small: false, in: store)
        XCTAssertEqual(DockGaps.count(in: store), 2)
        DockGaps.removeAll(in: store)
        let left = try XCTUnwrap(store.values[DockGaps.list]?.propertyList as? [NSDictionary])
        XCTAssertEqual(left, [app as NSDictionary])
    }
}

final class EfficiencyCoresTests: XCTestCase {
    func testOnlyWhatIsInsideTheBundleCounts() {
        let bundle = "/Applications/Photo.app"
        XCTAssertTrue(EfficiencyCores.belongs("/Applications/Photo.app/Contents/MacOS/Photo", to: bundle))
        XCTAssertTrue(EfficiencyCores.belongs("/Applications/Photo.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", to: bundle))
        XCTAssertFalse(EfficiencyCores.belongs("/Applications/Photo.app.old/Contents/MacOS/Photo", to: bundle))
        XCTAssertFalse(EfficiencyCores.belongs("/usr/bin/yes", to: "/"), "never a whole folder")
    }

    /// On a real app bundle with a real process of our own.
    func testFindsAndConfinesARunningProcess() throws {
        let bundle = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("\(UUID().uuidString).app")
        let binary = bundle.appendingPathComponent("Contents/MacOS/sleeper")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: binary.path)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let process = Process()
        process.executableURL = binary
        process.arguments = ["20"]
        try process.run()
        defer { process.terminate() }
        let real = realpath(bundle.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) } ?? bundle.path
        XCTAssertEqual(EfficiencyCores.processes(of: [real]), [real: [process.processIdentifier]])
        XCTAssertTrue(EfficiencyCores.set(true, for: process.processIdentifier))
        XCTAssertTrue(EfficiencyCores.set(false, for: process.processIdentifier))
        XCTAssertFalse(EfficiencyCores.set(true, for: 1), "processes of the system are out of reach")
    }
}
