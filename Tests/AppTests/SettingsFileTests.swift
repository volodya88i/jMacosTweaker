import Core
import ServiceManagement
import Shared
import XCTest

/// Reading settings back, from this Mac or from a file.
@MainActor
final class SettingsFileTests: XCTestCase {
    private func filled(_ defaults: MemoryDefaults = MemoryDefaults()) -> AppSettings {
        let settings = AppSettings(defaults: defaults)
        settings.stored.fan.saved = [NamedPreset(name: "Studio", curve: FanPreset.balanced.curve!, sensor: .gpu)]
        var scenario = Scenario(name: "Render")
        scenario.when.power = .adapter
        scenario.then.fan = .maximum
        settings.stored.scenarios = [scenario]
        return settings
    }

    private func json(_ settings: AppSettings) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: settings.exportData()!) as! [String: Any]
    }

    private func data(_ json: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: json) }

    // MARK: Loading

    func testAnUnknownModuleDoesNotLoseTheOthers() {
        let defaults = MemoryDefaults()
        let settings = filled(defaults)
        settings.updateWidget(.gpu) { $0.enabled = true; $0.style = .gauge }
        var file = json(settings)
        var widgets = file["widgets"] as! [[String: Any]]
        var future = widgets[0]
        future["module"] = "weather"
        widgets.append(future)
        file["widgets"] = widgets
        defaults.values["settings.v1"] = data(file)
        XCTAssertEqual(AppSettings(defaults: defaults).widget(.gpu).style, .gauge)
    }

    func testAnUnknownSensorDoesNotLoseTheOtherCurves() {
        let defaults = MemoryDefaults()
        let settings = filled(defaults)
        settings.stored.fan.saved.append(NamedPreset(name: "Night", curve: FanPreset.silent.curve!, sensor: .ssd))
        var file = json(settings)
        var fan = file["fan"] as! [String: Any]
        var saved = fan["saved"] as! [[String: Any]]
        saved[1]["sensor"] = ["enclosure": [String: Any]()]
        fan["saved"] = saved
        file["fan"] = fan
        defaults.values["settings.v1"] = data(file)
        XCTAssertEqual(AppSettings(defaults: defaults).stored.fan.saved.map(\.name), ["Studio"])
    }

    func testTheOLEDAppearanceOfOlderVersionsBecomesDarker() {
        for (saved, wanted) in [("oled", AppearanceChoice.darker), ("darker", .darker), ("dark", .dark), ("system", .system)] {
            let defaults = MemoryDefaults()
            var file = json(filled(defaults))
            file["appearance"] = saved
            defaults.values["settings.v1"] = data(file)
            let settings = AppSettings(defaults: defaults)
            XCTAssertEqual(settings.stored.appearance, wanted, saved)
            XCTAssertEqual(settings.stored.scenarios.count, 1)
            XCTAssertNil(defaults.values["settings.unreadable"], "nothing was lost")
        }
    }

    // MARK: Order of modules

    func testMovingAModuleSkipsTheOnesThisMacDoesNotHave() {
        let settings = filled()
        let shown: [Module] = [.cpu, .memory, .network, .disk]
        settings.moveWidget(.network, by: -1, among: shown.contains)
        XCTAssertEqual(settings.stored.widgets.map(\.module).filter(shown.contains), [.cpu, .network, .memory, .disk])
        settings.moveWidget(.cpu, by: 1, among: shown.contains)
        XCTAssertEqual(settings.stored.widgets.map(\.module).filter(shown.contains), [.network, .cpu, .memory, .disk])
        settings.moveWidget(.disk, by: 1, among: shown.contains)
        XCTAssertEqual(settings.stored.widgets.map(\.module).filter(shown.contains), [.network, .cpu, .memory, .disk])
        XCTAssertEqual(settings.stored.widgets.count, Module.allCases.count)
    }

    func testWhatCannotBeReadIsKeptOnce() {
        let defaults = MemoryDefaults()
        var file = json(filled(defaults))
        file["accent"] = ["ultraviolet": [String: Any]()]
        file["fan"] = (file["fan"] as! [String: Any]).merging(["perFan": ["0": "maximum", "1": "turbo"], "linked": false]) { $1 }
        let raw = data(file)
        defaults.values["settings.v1"] = raw
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.stored.fan.perFan, [0: .maximum], "the fan with the unknown mode loses only its own")
        XCTAssertEqual(settings.stored.scenarios.count, 1)
        XCTAssertEqual(defaults.values["settings.unreadable"] as? Data, raw)
        settings.stored.combined = true
        XCTAssertFalse(AppSettings(defaults: defaults).stored.scenarios.isEmpty)
        XCTAssertEqual(defaults.values["settings.unreadable"] as? Data, raw, "a document that reads well does not replace it")
    }

    func testAWholeDocumentLeavesNoCopy() {
        let defaults = MemoryDefaults()
        _ = filled(defaults)
        _ = AppSettings(defaults: defaults)
        XCTAssertNil(defaults.values["settings.unreadable"])
    }

    func testADocumentThatIsNoDocumentIsKeptToo() {
        let defaults = MemoryDefaults()
        defaults.values["settings.v1"] = Data("{".utf8)
        _ = AppSettings(defaults: defaults)
        XCTAssertEqual(defaults.values["settings.unreadable"] as? Data, Data("{".utf8))
    }

    // MARK: Import

    private func read(_ data: Data, over settings: AppSettings) -> Result<SettingsImport, SettingsImport.Problem> {
        SettingsImport.read(data, over: settings.stored)
    }

    func testFilesThatAreNotSettingsAreRefusedWithTheReason() throws {
        let settings = filled()
        let curves = String(decoding: try PresetFile.encode(settings.stored.fan.saved), as: UTF8.self)
        let cases: [(String, SettingsImport.Problem)] = [
            ("{}", .notSettings), (#"{"name":"some-package","version":"1.0.0"}"#, .notSettings), ("[]", .notSettings), ("x", .notSettings),
            (#"{"schema":1}"#, .notSettings), (#"{"schema":1,"migrations":1,"weather":true}"#, .notSettings),
            (#"{"schema":1,"widgets":"none"}"#, .notSettings), (#"{"widgets":[]}"#, .notSettings),
            (#"{"schema":1,"presets":[]}"#, .curves), (curves, .curves), (#"{"schema":2,"combined":true}"#, .newer),
            (String(decoding: settings.exportData()!, as: UTF8.self), .nothingNew)
        ]
        for (text, problem) in cases {
            guard case let .failure(found) = read(Data(text.utf8), over: settings) else { XCTFail("accepted \(text.prefix(60))"); continue }
            XCTAssertEqual(found, problem, String(text.prefix(60)))
        }
    }

    func testOnlyWhatTheFileContainsIsReplaced() throws {
        let settings = filled()
        settings.stored.temperatureUnit = .fahrenheit
        let file = Data(#"{"schema":1,"combined":true,"fan":{"preset":"maximum"}}"#.utf8)
        let found = try read(file, over: settings).get()
        XCTAssertFalse(settings.stored.combined, "reading changes nothing")
        settings.apply(found)
        XCTAssertTrue(settings.stored.combined)
        XCTAssertEqual(settings.stored.fan.preset, .maximum)
        XCTAssertEqual(settings.stored.fan.saved.map(\.name), ["Studio"])
        XCTAssertEqual(settings.stored.scenarios.count, 1)
        XCTAssertEqual(settings.stored.temperatureUnit, .fahrenheit)
        XCTAssertFalse(settings.stored.notifyHighTemperature)
    }

    func testAnExportComesBackWhole() throws {
        let source = filled()
        source.stored.accent = .custom(0x112233)
        source.stored.fan.linked = false
        source.stored.fan.perFan = [0: .custom, 1: .constant]
        source.stored.highTemperatureAt = 71.3
        source.updateWidget(.temperature) { $0.visibility = .above(60); $0.pinnedSensor = SensorID.smc("Tp1a") }
        let target = AppSettings(defaults: MemoryDefaults())
        target.apply(try read(source.exportData()!, over: target).get())
        XCTAssertEqual(target.exportData(), source.exportData())
    }

    func testTheQuestionNamesWhatWillBeReplacedAndWhatTheFileStarts() throws {
        let source = filled()
        source.stored.fan.protection.enabled = false
        source.stored.checkForUpdates = true
        source.stored.scenarios[0].name = "Night"
        let target = filled()
        let question = try read(source.exportData()!, over: target).get().question
        for part in ["fan settings", "scenarios (you have 1)", "update check", "overheat protection off", "uses the network", "“Night”"] {
            XCTAssertTrue(question.contains(part), "\(part) in: \(question)")
        }
        XCTAssertFalse(question.contains("menu bar items"), question)
        // The same changes the other way round start nothing.
        let back = try read(target.exportData()!, over: source).get().question
        XCTAssertFalse(back.contains("protection off") || back.contains("network"), back)
    }

    func testAnImportCanBeUndoneForThirtyDays() throws {
        let defaults = MemoryDefaults()
        let settings = filled(defaults)
        let before = settings.exportData()
        XCTAssertFalse(settings.canUndoImport)
        let file = try read(Data(#"{"schema":1,"scenarios":[],"fan":{"saved":[]}}"#.utf8), over: settings).get()
        settings.apply(file)
        XCTAssertTrue(settings.stored.scenarios.isEmpty)
        let later = AppSettings(defaults: defaults)
        XCTAssertTrue(later.canUndoImport)
        later.undoImport()
        XCTAssertEqual(later.exportData(), before)
        XCTAssertFalse(later.canUndoImport)
        later.apply(file, now: Date().addingTimeInterval(-31 * 24 * 3600))
        XCTAssertFalse(later.canUndoImport)
        XCTAssertFalse(AppSettings(defaults: defaults).canUndoImport)
        XCTAssertNil(defaults.values["settings.beforeImport"])
    }

    /// The power source in use decides the mode only if the file changes what it stands for.
    func testAnImportLeavesAModeChosenByHandUnlessItIsAboutPowerSources() throws {
        let bench = TestBench { $0.stored.fan.switchByPowerSource = true; $0.stored.fan.presetOnAdapter = .maximum }
        bench.plugIn(true)
        bench.control.select(preset: .custom)
        func load(_ text: String) throws {
            bench.settings.apply(try read(Data(text.utf8), over: bench.settings).get())
            bench.control.powerSourceChanged()
        }
        try load(#"{"schema":1,"fan":{"response":"calm"}}"#)
        XCTAssertEqual(bench.settings.stored.fan.preset, .custom)
        try load(#"{"schema":1,"fan":{"presetOnAdapter":"constant"}}"#)
        XCTAssertEqual(bench.settings.stored.fan.preset, .constant)
    }

    func testUndoBringsBackAModeChosenByHand() throws {
        let bench = TestBench { $0.stored.fan.switchByPowerSource = true; $0.stored.fan.presetOnAdapter = .maximum }
        bench.plugIn(true)
        bench.control.select(preset: .custom)
        let before = bench.settings.exportData()
        bench.settings.apply(try read(Data(#"{"schema":1,"fan":{"switchByPowerSource":false,"preset":"system"}}"#.utf8), over: bench.settings).get())
        bench.control.powerSourceChanged()
        XCTAssertEqual(bench.settings.stored.fan.preset, .system)
        bench.settings.undoImport()
        bench.control.powerSourceChanged()
        XCTAssertEqual(bench.settings.exportData(), before)
    }

    func testNumbersListsAndNamesFromAFileAreLimited() throws {
        let source = filled()
        var many = source.stored
        many.fan.constantPercent = 1e300
        many.highTemperatureAt = -1e300
        many.charge.limit = 5000
        many.charge.heatLimit = 1e300
        many.charge.topUp = true
        many.charge.pause = ChargePause(until: nil, untilPercent: 30)
        many.fan.protection = OverheatProtection(enabled: true, sustainedCelsius: 1e300, criticalCelsius: 1e300)
        let curve = FanPreset.balanced.curve!
        many.fan.saved = (0..<60).map { _ in NamedPreset(name: String(repeating: "n", count: 300), curve: curve, sensor: .gpu) }
        many.scenarios = (0..<60).map { _ in
            var scenario = Scenario(name: String(repeating: "s", count: 300))
            scenario.when.apps = (0..<60).map { ScenarioApp(id: "app\($0)", name: String(repeating: "a", count: 300)) }
            scenario.then.fan = .fixed(percent: 1e300)
            return scenario
        }
        for index in many.widgets.indices {
            many.widgets[index].warningAt = 1e300
            many.widgets[index].visibility = .above(-1e300)
            many.widgets[index].interval = 1e300
        }
        let found = try read(try JSONEncoder().encode(many), over: source).get()
        let result = found.settings
        XCTAssertEqual(result.fan.constantPercent, 100)
        XCTAssertEqual(result.highTemperatureAt, 40)
        XCTAssertEqual(result.charge.limit, 100)
        XCTAssertEqual(result.charge.heatLimit, 50)
        XCTAssertFalse(result.charge.topUp)
        XCTAssertNil(result.charge.pause)
        XCTAssertEqual(result.fan.protection, many.fan.protection.clamped)
        XCTAssertLessThanOrEqual(result.fan.protection.criticalCelsius, 110)
        XCTAssertEqual(result.fan.saved.count, 50)
        XCTAssertEqual(Set(result.fan.saved.map(\.name)).count, 50)
        XCTAssertLessThan(result.fan.saved.map(\.name.count).max() ?? 0, 110)
        XCTAssertEqual(result.scenarios.count, 50)
        XCTAssertEqual(result.scenarios[0].when.apps.count, 50)
        XCTAssertEqual(result.scenarios[0].name.count, 100)
        XCTAssertEqual(result.scenarios[0].when.apps[0].name.count, 100)
        XCTAssertEqual(result.scenarios[0].then.fan, .fixed(percent: 100))
        for widget in result.widgets {
            XCTAssertEqual(widget.warningAt, widget.module.thresholdRange.upperBound)
            XCTAssertEqual(widget.visibility, .above(0))
            XCTAssertTrue(Module.intervals.contains(widget.interval))
        }
        XCTAssertTrue(found.question.contains("left out"), found.question)
    }

    // MARK: Curves

    func testCurvesOfTheSameNameStayApart() throws {
        let quiet = NamedPreset(name: " Quiet ", curve: FanPreset.silent.curve!, sensor: .gpu)
        let file = try PresetFile.encode([quiet, NamedPreset(name: "Quiet", curve: FanPreset.balanced.curve!, sensor: .ssd), NamedPreset(name: " ", curve: quiet.curve, sensor: .gpu)])
        let bench = TestBench()
        bench.settings.stored.fan.saved = try PresetFile.decode(file).get()
        XCTAssertEqual(bench.settings.stored.fan.saved.map(\.name), ["Quiet", "Quiet 2"])
        bench.control.deleteCurve("Quiet")
        XCTAssertEqual(bench.settings.stored.fan.saved.map(\.sensor), [.ssd])
    }

    func testCurvesFromAFileAreLimited() throws {
        let curve = FanPreset.silent.curve!
        let many = try PresetFile.encode((0..<80).map { NamedPreset(name: "\($0)", curve: curve, sensor: .gpu) })
        XCTAssertEqual(try PresetFile.decode(many).get().count, 50)
        let long = FanCurve(points: (0..<100).map { CurvePoint(temperature: Double($0), percent: Double($0)) })
        XCTAssertEqual(PresetFile.decode(try PresetFile.encode([NamedPreset(name: "Long", curve: long, sensor: .gpu)])), .failure(.invalidCurve("Long")))
    }

    // MARK: Failures that used to be silent

    func testFailuresHaveALineOfText() {
        XCTAssertNotNil(FileExport.write(Data(), to: URL(fileURLWithPath: "/dev/null/settings.json")))
        XCTAssertNil(FileImport.read(URL(fileURLWithPath: "/dev/null/settings.json")))
        XCTAssertNil(LoginItemState(.enabled).note)
        XCTAssertTrue(LoginItemState(.requiresApproval).isOn)
        XCTAssertNotNil(LoginItemState(.requiresApproval).note)
        XCTAssertNotNil(LoginItemState(.notRegistered, failed: true).note)
    }

    func testTextsUseTheChosenUnit() {
        XCTAssertEqual(Format.temperature(110, unit: .fahrenheit, withUnit: true), "230°F")
        XCTAssertEqual(Format.temperatureDifference(8, unit: .fahrenheit), "14°F")
        XCTAssertEqual(Format.temperatureDifference(8, unit: .celsius), "8°")
    }
}
