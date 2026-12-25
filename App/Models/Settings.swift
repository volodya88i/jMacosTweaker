import Core
import Foundation
import Observation
import Shared

struct FanSettings: Codable, Hashable, Sendable {
    var preset = FanPreset.system
    var constantPercent = 0.0
    var customCurve = FanPreset.balanced.curve ?? FanCurve(points: [])
    var sensor = ControlSensor.hottest
    var linked = true
    var perFan: [Int: FanPreset] = [:]
    var switchByPowerSource = false
    var presetOnAdapter = FanPreset.system
    var presetOnBattery = FanPreset.system
    var saved: [NamedPreset] = []
    /// How quickly curves follow a rise. Normal skips spikes shorter than 10 s.
    var response = FanResponse.normal
    /// On by default. The owner can move its limits or turn it off.
    var protection = OverheatProtection.standard

    init() {}

    /// The mode the owner gave a fan. Every view and the request to the helper read it here.
    func mode(of fan: Int) -> FanPreset { linked ? preset : perFan[fan] ?? .system }

    /// One mode for all fans, linked again if they were not.
    mutating func setAll(_ mode: FanPreset) {
        preset = mode
        linked = true
        perFan = [:]
    }

    /// Every fan keeps doing what it does.
    mutating func unlink(count: Int) {
        guard linked else { return }
        perFan = Dictionary(uniqueKeysWithValues: (0..<count).map { ($0, preset) })
        linked = false
    }

    /// All fans follow the first one. The mode they last shared can be long out of date.
    mutating func link() {
        if !linked { setAll(mode(of: 0)) }
    }

    /// Missing fields keep their defaults, so settings from an older version keep everything they had.
    init(from decoder: any Decoder) throws {
        let file = try TolerantReader(decoder, keyedBy: CodingKeys.self)
        let base = FanSettings()
        preset = file.value(.preset, base.preset)
        constantPercent = file.value(.constantPercent, base.constantPercent)
        customCurve = file.value(.customCurve, base.customCurve)
        sensor = file.value(.sensor, base.sensor)
        linked = file.value(.linked, base.linked)
        perFan = file.entries(.perFan, base.perFan)
        switchByPowerSource = file.value(.switchByPowerSource, base.switchByPowerSource)
        presetOnAdapter = file.value(.presetOnAdapter, base.presetOnAdapter)
        presetOnBattery = file.value(.presetOnBattery, base.presetOnBattery)
        saved = file.list(.saved, base.saved)
        response = file.value(.response, base.response)
        let limits = file.value(.protection, base.protection)
        // Every chip had the same limits up to 0.3.4. Whoever never moved them gets the ones for this chip.
        protection = limits == ChipThermals.conservative.standard ? base.protection : limits
    }
}

enum AccentChoice: Codable, Hashable, Sendable, CaseIterable {
    case none, blue, violet, teal, green, pink
    case custom(UInt32)

    /// The presets. Custom is offered separately through a color well. `none` follows the system accent color; the
    /// case keeps its name so settings saved by earlier versions still load.
    static let allCases: [AccentChoice] = [.none, .blue, .violet, .teal, .green, .pink]

    var title: String {
        switch self {
        case .none: String(localized: "System")
        case .blue: String(localized: "Blue")
        case .violet: String(localized: "Violet")
        case .teal: String(localized: "Teal")
        case .green: String(localized: "Green")
        case .pink: String(localized: "Pink")
        case .custom: String(localized: "Custom")
        }
    }
}

enum AppearanceChoice: String, Codable, CaseIterable, Sendable {
    case system, light, dark, darker

    /// 0.3.3 and 0.3.4 also had "oled". Darker is the closest to it.
    init(from decoder: any Decoder) throws {
        let name = try decoder.singleValueContainer().decode(String.self)
        guard let choice = Self(rawValue: name == "oled" ? Self.darker.rawValue : name) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown appearance \(name)"))
        }
        self = choice
    }

    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .dark: String(localized: "Dark")
        case .light: String(localized: "Light")
        case .darker: String(localized: "Darker")
        }
    }
}

enum TemperatureUnit: String, Codable, CaseIterable, Sendable {
    case celsius, fahrenheit

    var title: String { self == .celsius ? "°C" : "°F" }
}

enum Module: String, Codable, CaseIterable, Identifiable, Sendable {
    case cpu, memory, gpu, temperature, fans, battery, power, network, disk

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .memory: String(localized: "Memory")
        case .gpu: String(localized: "GPU")
        case .temperature: String(localized: "Temperature")
        case .fans: String(localized: "Fans")
        case .battery: String(localized: "Battery")
        case .power: String(localized: "Power")
        case .network: String(localized: "Network")
        case .disk: String(localized: "Disk")
        }
    }

    /// The tiny label in the menu bar.
    var shortLabel: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .memory: String(localized: "RAM")
        case .gpu: String(localized: "GPU")
        case .temperature: String(localized: "TEMP")
        case .fans: String(localized: "FAN")
        case .battery: String(localized: "BAT")
        case .power: String(localized: "PWR")
        case .network: String(localized: "NET")
        case .disk: String(localized: "DISK")
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "square.stack.3d.up"
        case .temperature: "thermometer.medium"
        case .fans: "fan"
        case .battery: "battery.75percent"
        case .power: "bolt"
        case .network: "network"
        case .disk: "internaldrive"
        }
    }

    var sources: Set<SampleSource> {
        switch self {
        case .cpu: [.cpu]
        case .memory: [.memory]
        case .gpu: [.gpu]
        case .temperature: [.temperatureSummary]
        case .fans: [.fans]
        case .battery: [.battery]
        case .power: [.battery, .power]
        case .network: [.network]
        case .disk: [.disk]
        }
    }

    /// The unit of thresholds and visibility values. Temperature is stored in °C and converted for display.
    var thresholdUnit: String {
        switch self {
        case .cpu, .memory, .gpu, .battery: "%"
        case .temperature: "°"
        case .fans: "rpm"
        case .power: "W"
        case .network, .disk: "MB/s"
        }
    }

    /// What a threshold can sensibly be, in that unit. Values from a file are brought back into it.
    var thresholdRange: ClosedRange<Double> {
        switch self {
        case .cpu, .memory, .gpu, .battery: 0...100
        case .temperature: 0...150
        case .fans: 0...30_000
        case .power: 0...1000
        case .network, .disk: 0...100_000
        }
    }

    var allowedStyles: [WidgetStyle] {
        switch self {
        case .cpu, .memory, .gpu, .battery: WidgetStyle.allCases
        case .temperature, .fans: [.text, .iconValue, .sparkline, .bar, .gauge]
        case .power, .network, .disk: [.text, .iconValue, .sparkline]
        }
    }

    /// Default interval. Battery changes slowly and also gets OS notifications.
    var defaultInterval: TimeInterval {
        self == .battery ? 10 : 5
    }

    /// The update intervals offered. Faster than 2 s cost more than they show; slower than 10 s looked frozen.
    static let intervals: [TimeInterval] = [2, 3, 5, 10]
}

enum WidgetStyle: String, Codable, CaseIterable, Sendable {
    case text, iconValue, bar, sparkline, gauge

    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .iconValue: String(localized: "Icon and value")
        case .bar: String(localized: "Mini bar")
        case .sparkline: String(localized: "Sparkline")
        case .gauge: String(localized: "Mini gauge")
        }
    }
}

enum VisibilityRule: Codable, Hashable, Sendable {
    case always
    /// Shown only at or above this value, in the module's own unit.
    case above(Double)
    case below(Double)
    case whileCharging
    case onBattery
}

struct WidgetConfig: Codable, Hashable, Identifiable, Sendable {
    var module: Module
    var enabled: Bool
    var style: WidgetStyle = .text
    var interval: TimeInterval
    /// Value at which the widget turns the warning or critical color. For Battery, lower is worse.
    var warningAt: Double?
    var criticalAt: Double?
    var visibility: VisibilityRule = .always
    /// Temperature module only: a pinned sensor. Nil shows the hottest.
    var pinnedSensor: SensorID?
    var showsLabel = true

    var id: Module { module }

    static func standard(_ module: Module) -> WidgetConfig {
        var config = WidgetConfig(module: module, enabled: module == .cpu || module == .memory, interval: module.defaultInterval)
        switch module {
        case .temperature:
            config.warningAt = 85
            config.criticalAt = 95
        case .battery:
            config.warningAt = 20
            config.criticalAt = 10
        default:
            break
        }
        return config
    }
}

/// User settings, stored as one JSON document in defaults so schema changes stay in one place.
@MainActor
@Observable
final class AppSettings {
    struct Stored: Codable, Sendable {
        static let currentSchema = 1
        var schema = Stored.currentSchema
        var accent = AccentChoice.none
        var appearance = AppearanceChoice.system
        var temperatureUnit = TemperatureUnit.celsius
        var widgets = Module.allCases.map(WidgetConfig.standard)
        var combined = false
        var notifyHighTemperature = false
        var highTemperatureAt = 95.0
        var notifyChargeLimit = false
        var hasCompletedOnboarding = false
        var fan = FanSettings()
        var charge = ChargeRequest.off
        var scenarios: [Scenario] = []
        /// Off by default: until it is on, the app makes no network request.
        var checkForUpdates = false
        /// Days the history is kept. 0 keeps none.
        var historyDays = 30
        /// One-time changes already applied to this file. 1: notifications off by default (0.2.2).
        var migrations = Stored.currentMigrations

        static let currentMigrations = 1

        init() {}

        /// Missing fields keep their defaults, so a file from an older version still loads.
        init(from decoder: any Decoder) throws {
            let file = try TolerantReader(decoder, keyedBy: CodingKeys.self)
            let base = Stored()
            schema = file.value(.schema, base.schema)
            accent = file.value(.accent, base.accent)
            appearance = file.value(.appearance, base.appearance)
            temperatureUnit = file.value(.temperatureUnit, base.temperatureUnit)
            widgets = file.list(.widgets, base.widgets)
            combined = file.value(.combined, base.combined)
            notifyHighTemperature = file.value(.notifyHighTemperature, base.notifyHighTemperature)
            highTemperatureAt = file.value(.highTemperatureAt, base.highTemperatureAt)
            notifyChargeLimit = file.value(.notifyChargeLimit, base.notifyChargeLimit)
            hasCompletedOnboarding = file.value(.hasCompletedOnboarding, base.hasCompletedOnboarding)
            fan = file.value(.fan, base.fan)
            charge = file.value(.charge, base.charge)
            scenarios = file.list(.scenarios, base.scenarios)
            checkForUpdates = file.value(.checkForUpdates, base.checkForUpdates)
            historyDays = file.value(.historyDays, base.historyDays)
            // A file without the field predates every migration.
            migrations = file.value(.migrations, 0)
        }
    }

    private static let key = "settings.v1"
    private static let sidebarKey = "sidebar.hidden"
    private static let powerSourceKey = "fans.lastPowerSource"
    /// The last document that could not be read completely, exactly as it was.
    private static let unreadableKey = "settings.unreadable"
    private static let beforeImportKey = "settings.beforeImport"
    private static let importedOnKey = "settings.importedOn"
    private static let powerSourceBeforeImportKey = "settings.powerSourceBeforeImport"
    private let defaults: UserDefaults

    var stored: Stored {
        didSet { save() }
    }

    /// The state of the window, like its frame, and not part of `stored`: changes there also update the menu bar, alerts
    /// and fan control, which the sidebar's animation should not have to wait for.
    var hidesSidebar: Bool {
        didSet { defaults.set(hidesSidebar, forKey: Self.sidebarKey) }
    }

    /// The power source "Switch mode by power source" last acted on. Not part of `stored`, because it is about this Mac now.
    @ObservationIgnored var lastPowerSource: PowerSource? {
        didSet { defaults.set(lastPowerSource?.rawValue, forKey: Self.powerSourceKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        lastPowerSource = defaults.string(forKey: Self.powerSourceKey).flatMap(PowerSource.init(rawValue:))
        hidesSidebar = defaults.bool(forKey: Self.sidebarKey)
        importedOn = defaults.object(forKey: Self.importedOnKey) as? Date
        guard let data = defaults.data(forKey: Self.key) else {
            stored = Stored()
            return
        }
        let document = Self.read(data)
        stored = document.map { Self.normalized($0.stored) } ?? Stored()
        // An older version cannot read all of what a newer one saved, and the next change would overwrite it for good.
        if document?.isWhole != true { defaults.set(data, forKey: Self.unreadableKey) }
        // didSet does not run in init, so a migration is written here.
        if let document, document.stored.migrations < Stored.currentMigrations { save() }
        if importedOn != nil, !canUndoImport { forgetImport() }
    }

    struct Document {
        var stored: Stored
        /// Fields with a value that means nothing to this version, such as `widgets` or `fan.sensor`. They hold defaults.
        var unreadable: Set<String>
        /// False if anything was left out, a single entry of a list included.
        var isWhole: Bool
    }

    /// Field by field and entry by entry. Nil if it is not a document at all.
    static func read(_ data: Data) -> Document? {
        let losses = DecodingLosses()
        let decoder = JSONDecoder()
        decoder.userInfo[.losses] = losses
        guard let stored = try? decoder.decode(Stored.self, from: data) else { return nil }
        let isWhole = losses.fields.isEmpty && losses.entries == 0 && stored.schema <= Stored.currentSchema
            && stored.fan.saved.allSatisfy(isUsable)
        return Document(stored: stored, unreadable: losses.fields, isWhole: isWhole)
    }

    private static func isUsable(_ preset: NamedPreset) -> Bool {
        guard case .success = CurveMath.validate(preset.curve) else { return false }
        return !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Adds modules introduced after the file was written, drops duplicates, and brings every number back into the range
    /// the UI can set. Settings files are imported from anywhere, and defaults can be edited by hand: an update interval
    /// of 0 would make the sampler spin.
    static func normalized(_ value: Stored) -> Stored {
        var result = value
        result.schema = Stored.currentSchema
        var seen = Set<Module>()
        result.widgets = value.widgets.filter { seen.insert($0.module).inserted }
        for module in Module.allCases where !seen.contains(module) {
            var config = WidgetConfig.standard(module)
            config.enabled = false
            result.widgets.append(config)
        }
        for index in result.widgets.indices {
            var config = result.widgets[index]
            // Snapped to an offered value; earlier versions also offered 1, 30 and 60 s.
            let interval = config.interval.isFinite ? config.interval : config.module.defaultInterval
            config.interval = Module.intervals.min { abs($0 - interval) < abs($1 - interval) } ?? config.module.defaultInterval
            let range = config.module.thresholdRange
            func inRange(_ value: Double) -> Double? { value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : nil }
            config.warningAt = config.warningAt.flatMap(inRange)
            config.criticalAt = config.criticalAt.flatMap(inRange)
            switch config.visibility {
            case let .above(limit): config.visibility = inRange(limit).map(VisibilityRule.above) ?? .always
            case let .below(limit): config.visibility = inRange(limit).map(VisibilityRule.below) ?? .always
            case .always, .whileCharging, .onBattery: break
            }
            result.widgets[index] = config
        }
        result.historyDays = min(max(result.historyDays, 0), 30)
        result.highTemperatureAt = result.highTemperatureAt.isFinite ? min(max(result.highTemperatureAt, 40), 120) : 95
        let percent = result.fan.constantPercent
        result.fan.constantPercent = percent.isFinite ? min(max(percent, 0), 100) : 0
        if case .failure = CurveMath.validate(result.fan.customCurve) {
            result.fan.customCurve = FanPreset.balanced.curve ?? result.fan.customCurve
        }
        result.fan.saved = NamedPreset.withUniqueNames(result.fan.saved.filter(isUsable))
        result.fan.perFan = result.fan.perFan.filter { (0..<10).contains($0.key) }
        result.charge = ChargeStateMachine.clamped(result.charge)
        // A pause lives in the helper only.
        result.charge.pause = nil
        result.scenarios = ScenarioRules.normalized(result.scenarios)
        // Notifications are opt-in. Versions before 0.2.2 could leave them on, so they are turned off once; the owner can
        // turn them back on in Settings.
        if result.migrations < 1 {
            result.notifyHighTemperature = false
            result.notifyChargeLimit = false
        }
        result.migrations = max(result.migrations, Stored.currentMigrations)
        // Curves are never weaker than macOS. The helper enforces this too; lifting here keeps the editor honest.
        result.fan = retiringBuiltInPresets(result.fan)
        result.fan.protection = result.fan.protection.clamped
        result.fan.customCurve = CurveMath.liftedToFloor(result.fan.customCurve)
        for index in result.fan.saved.indices {
            result.fan.saved[index].curve = CurveMath.liftedToFloor(result.fan.saved[index].curve)
        }
        return result
    }

    /// Silent, Balanced and Performance are no longer offered. One that is selected becomes the Custom curve and a saved
    /// curve of the same name, so nothing changes for the owner; elsewhere, such as per fan, they become Custom.
    static func retiringBuiltInPresets(_ fan: FanSettings) -> FanSettings {
        var result = fan
        if let curve = fan.preset.curve {
            result.customCurve = curve
            if !result.saved.contains(where: { $0.name == fan.preset.title }) {
                result.saved.append(NamedPreset(name: fan.preset.title, curve: curve, sensor: fan.sensor))
            }
            result.preset = .custom
        }
        result.perFan = fan.perFan.mapValues { $0.isRetired ? .custom : $0 }
        if fan.presetOnAdapter.isRetired { result.presetOnAdapter = .custom }
        if fan.presetOnBattery.isRetired { result.presetOnBattery = .custom }
        return result
    }

    var showsOnboarding: Bool {
        #if DEBUG
        // It would cover the pages these runs take pictures of.
        if CommandLine.arguments.contains(where: ["--snapshots", "--sizes", "--looks", "--sidebar", "--scenarios"].contains) { return false }
        #endif
        return !stored.hasCompletedOnboarding
    }

    private func save() {
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: Self.key)
        }
    }

    func updateWidget(_ module: Module, _ change: (inout WidgetConfig) -> Void) {
        guard let index = stored.widgets.firstIndex(where: { $0.module == module }) else { return }
        // Changed on a copy. Changing `stored.widgets[index]` in place held write access to `stored` for the whole closure,
        // so a closure that read any setting, such as the temperature unit, crashed the app (owner report, 2026-11-20:
        // three crashes setting the Temperature module's "Show above" value).
        var widget = stored.widgets[index]
        change(&widget)
        stored.widgets[index] = widget
    }

    func widget(_ module: Module) -> WidgetConfig {
        stored.widgets.first { $0.module == module } ?? .standard(module)
    }

    /// Moves a module to where another one is, for drag and drop.
    func moveWidget(_ module: Module, to target: Module) {
        guard module != target, let from = stored.widgets.firstIndex(where: { $0.module == module }),
              let to = stored.widgets.firstIndex(where: { $0.module == target }) else { return }
        var widgets = stored.widgets
        let moving = widgets.remove(at: from)
        widgets.insert(moving, at: to)
        stored.widgets = widgets
    }

    /// One place up or down among the modules on show. Trading places with one this Mac does not have changes nothing to see.
    func moveWidget(_ module: Module, by offset: Int, among isShown: (Module) -> Bool) {
        let shown = stored.widgets.map(\.module).filter(isShown)
        guard let index = shown.firstIndex(of: module), shown.indices.contains(index + offset) else { return }
        moveWidget(module, to: shown[index + offset])
    }

    func exportData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(stored)
    }

    // MARK: Import

    /// When a file last replaced settings. Those from before are kept until the next import, or for 30 days.
    private(set) var importedOn: Date?

    var canUndoImport: Bool {
        guard let importedOn else { return false }
        return Date().timeIntervalSince(importedOn) < 30 * 24 * 3600
    }

    /// Only after the owner has agreed to `file.question`.
    func apply(_ file: SettingsImport, now: Date = Date()) {
        guard let document = try? JSONEncoder().encode(stored) else { return }
        defaults.set(document, forKey: Self.beforeImportKey)
        defaults.set(now, forKey: Self.importedOnKey)
        defaults.set(lastPowerSource?.rawValue, forKey: Self.powerSourceBeforeImportKey)
        importedOn = now
        let (old, new) = (stored.fan, file.settings.fan)
        // What the power source in use stands for can be another mode now. Otherwise the mode in the file, or the one
        // chosen by hand, stays.
        if (old.switchByPowerSource, old.presetOnAdapter, old.presetOnBattery) != (new.switchByPowerSource, new.presetOnAdapter, new.presetOnBattery) {
            lastPowerSource = nil
        }
        stored = file.settings
    }

    func undoImport() {
        guard let data = defaults.data(forKey: Self.beforeImportKey), let old = Self.read(data) else { return }
        lastPowerSource = defaults.string(forKey: Self.powerSourceBeforeImportKey).flatMap(PowerSource.init(rawValue:))
        forgetImport()
        stored = Self.normalized(old.stored)
    }

    private func forgetImport() {
        defaults.removeObject(forKey: Self.beforeImportKey)
        defaults.removeObject(forKey: Self.importedOnKey)
        defaults.removeObject(forKey: Self.powerSourceBeforeImportKey)
        importedOn = nil
    }
}

/// What a decoder could not read.
final class DecodingLosses: @unchecked Sendable {
    var fields: Set<String> = []
    var entries = 0
}

extension CodingUserInfoKey {
    static let losses = CodingUserInfoKey(rawValue: "losses")!
}

/// Reads settings one field at a time and lists one entry at a time, so what a newer version added or a hand broke costs
/// only itself. Missing fields keep their defaults. Everything left out is noted.
private struct TolerantReader<Key: CodingKey> {
    private let container: KeyedDecodingContainer<Key>
    private let losses: DecodingLosses?

    init(_ decoder: any Decoder, keyedBy: Key.Type) throws {
        container = try decoder.container(keyedBy: Key.self)
        losses = decoder.userInfo[.losses] as? DecodingLosses
    }

    func value<Value: Decodable>(_ key: Key, _ fallback: Value) -> Value {
        do {
            return try container.decodeIfPresent(Value.self, forKey: key) ?? fallback
        } catch {
            losses?.fields.insert((container.codingPath + [key]).map(\.stringValue).joined(separator: "."))
            return fallback
        }
    }

    func list<Value: Decodable>(_ key: Key, _ fallback: [Value]) -> [Value] {
        guard let found = value(key, [Lenient<Value>]?.none) else { return fallback }
        losses?.entries += found.count { $0.value == nil }
        return found.compactMap(\.value)
    }

    func entries<Value: Decodable>(_ key: Key, _ fallback: [Int: Value]) -> [Int: Value] {
        guard let found = value(key, [Int: Lenient<Value>]?.none) else { return fallback }
        losses?.entries += found.values.count { $0.value == nil }
        return found.compactMapValues(\.value)
    }
}
