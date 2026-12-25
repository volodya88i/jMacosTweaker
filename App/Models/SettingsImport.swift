import Core
import Foundation
import Shared

/// A settings file that has been read and checked. Nothing changes until the owner has agreed to `question` and it is
/// handed to `AppSettings.apply`.
@MainActor
struct SettingsImport {
    /// The present settings with everything the file contains in its place. What it does not mention stays.
    let settings: AppSettings.Stored
    /// Names what will be replaced, and says so if the file weakens or starts something.
    let question: String

    enum Problem: Error, Equatable {
        case notSettings, curves, newer, nothingNew

        var text: String {
            switch self {
            case .notSettings: String(localized: "Nothing was changed: this is not a Gliese settings file.")
            case .curves: String(localized: "Nothing was changed: this file contains fan curves. Import it on the Fans page, beside the saved curves.")
            case .newer: String(localized: "Nothing was changed: this file is from a newer version of Gliese.")
            case .nothingNew: String(localized: "Nothing was changed: this file contains the settings you already have.")
            }
        }
    }

    private static let maxEntries = 50
    private static let maxNameLength = 100
    /// Bundle and sensor identifiers.
    private static let maxIdentifierLength = 255
    /// About the file and this Mac, not something the owner would miss.
    private static let bookkeeping: Set<String> = ["schema", "migrations", "hasCompletedOnboarding"]

    static func read(_ data: Data, over current: AppSettings.Stored) -> Result<SettingsImport, Problem> {
        guard let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.notSettings) }
        if file["presets"] != nil { return .failure(.curves) }
        guard let schema = file["schema"] as? Int, schema >= 1 else { return .failure(.notSettings) }
        guard schema <= AppSettings.Stored.currentSchema else { return .failure(.newer) }
        guard let document = AppSettings.read(data) else { return .failure(.notSettings) }
        let (limited, isShortened) = limited(document.stored)
        guard var merged = object(current), let new = object(AppSettings.normalized(limited)) else { return .failure(.notSettings) }

        /// Copies what the file says, field by field. A field it has but that cannot be read keeps the present value.
        func copy(_ source: [String: Any], from new: [String: Any], into target: inout [String: Any], path: String) -> Bool {
            var isAny = false
            for (key, value) in source where !(value is NSNull) && !document.unreadable.contains(path + key) {
                guard let replacement = new[key], !bookkeeping.contains(path + key) else { continue }
                target[key] = replacement
                isAny = true
            }
            return isAny
        }
        var fan = merged["fan"] as? [String: Any] ?? [:]
        let hasFan = copy(file["fan"] as? [String: Any] ?? [:], from: new["fan"] as? [String: Any] ?? [:], into: &fan, path: "fan.")
        let hasOther = copy(file.filter { $0.key != "fan" }, from: new, into: &merged, path: "")
        guard hasFan || hasOther else { return .failure(.notSettings) }
        merged["fan"] = fan

        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged), let result = AppSettings.read(mergedData)?.stored else {
            return .failure(.notSettings)
        }
        let settings = AppSettings.normalized(result)
        let replaced = differences(from: current, to: settings)
        guard !replaced.isEmpty else { return .failure(.nothingNew) }
        return .success(SettingsImport(
            settings: settings,
            question: question(replaced: replaced, from: current, to: settings, isWhole: document.isWhole && !isShortened)
        ))
    }

    private static func object(_ settings: AppSettings.Stored) -> [String: Any]? {
        (try? JSONEncoder().encode(settings)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    // MARK: Limits

    /// Lists and names of a length someone could have made by hand. Numbers are brought into range by `normalized`.
    private static func limited(_ value: AppSettings.Stored) -> (settings: AppSettings.Stored, isShortened: Bool) {
        func name(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength)) }
        func sensor(_ sensor: ControlSensor) -> ControlSensor {
            guard case let .custom(ids, useAverage) = sensor else { return sensor }
            return .custom(ids: ids.filter { $0.count <= maxIdentifierLength }.prefix(maxEntries).map { $0 }, useAverage: useAverage)
        }
        var result = value
        result.fan.sensor = sensor(value.fan.sensor)
        result.fan.customCurve.points = Array(value.fan.customCurve.points.prefix(PresetFile.maxPoints))
        result.fan.saved = value.fan.saved.filter { $0.curve.points.count <= PresetFile.maxPoints }.prefix(PresetFile.maxPresets).map {
            NamedPreset(name: name($0.name), curve: $0.curve, sensor: sensor($0.sensor))
        }
        result.scenarios = value.scenarios.prefix(maxEntries).map { scenario in
            var item = scenario
            item.name = name(scenario.name)
            item.when.apps = scenario.when.apps.filter { $0.id.count <= maxIdentifierLength }.prefix(maxEntries).map { ScenarioApp(id: $0.id, name: name($0.name)) }
            if case let .curve(curve) = scenario.then.fan { item.then.fan = .curve(name: name(curve)) }
            return item
        }
        for index in result.widgets.indices where result.widgets[index].pinnedSensor.map({ $0.rawValue.count > maxIdentifierLength }) ?? false {
            result.widgets[index].pinnedSensor = nil
        }
        // One charge to 100% that was running when the file was written.
        result.charge.topUp = false
        return (result, result.fan.saved.count < value.fan.saved.count || result.scenarios.count < value.scenarios.count)
    }

    // MARK: Question

    private static func differences(from old: AppSettings.Stored, to new: AppSettings.Stored) -> [String] {
        func own(_ title: String, _ count: Int) -> String { count == 0 ? title : String(localized: "\(title) (you have \(count))") }
        var otherFan = new.fan
        otherFan.saved = old.fan.saved
        let areas: [(Bool, String)] = [
            (old.accent != new.accent || old.appearance != new.appearance || old.temperatureUnit != new.temperatureUnit, String(localized: "appearance")),
            (old.widgets != new.widgets || old.combined != new.combined, String(localized: "menu bar items")),
            (old.fan != otherFan, String(localized: "fan settings")),
            (old.fan.saved != new.fan.saved, own(String(localized: "saved curves"), old.fan.saved.count)),
            (old.scenarios != new.scenarios, own(String(localized: "scenarios"), old.scenarios.count)),
            (old.charge != new.charge, String(localized: "charge limit")),
            (old.notifyHighTemperature != new.notifyHighTemperature || old.highTemperatureAt != new.highTemperatureAt
                || old.notifyChargeLimit != new.notifyChargeLimit, String(localized: "notifications")),
            (old.checkForUpdates != new.checkForUpdates, String(localized: "update check")),
            (old.historyDays != new.historyDays, String(localized: "how long the history is kept"))
        ]
        return areas.filter(\.0).map(\.1)
    }

    private static func question(replaced: [String], from old: AppSettings.Stored, to new: AppSettings.Stored, isWhole: Bool) -> String {
        var lines = [String(localized: "This will be replaced: \(replaced.joined(separator: ", ")).")]
        if old.fan.protection.enabled, !new.fan.protection.enabled {
            lines.append(String(localized: "The file turns overheat protection off."))
        }
        if !old.checkForUpdates, new.checkForUpdates {
            lines.append(String(localized: "The file turns on the daily check for updates, which uses the network."))
        }
        let starting = new.scenarios.filter { $0.isOn && !old.scenarios.contains($0) }
        if !starting.isEmpty {
            let names = starting.prefix(3).map { "“\($0.name)”" }.joined(separator: ", ") + (starting.count > 3 ? "…" : "")
            lines.append(String(localized: "The file contains scenarios that are turned on (\(starting.count)): \(names)."))
        }
        if !isWhole { lines.append(String(localized: "Some of the file cannot be used and is left out.")) }
        lines.append(String(localized: "You can undo this for 30 days."))
        return lines.joined(separator: "\n\n")
    }
}
