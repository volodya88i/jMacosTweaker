import Foundation

/// One preference value. `other` carries anything a tweak never writes itself, so an original of any type can be put back.
public enum TweakValue: Codable, Hashable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case other(Data)

    public init?(propertyList value: Any?) {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.intValue)
            }
        } else if let text = value as? String {
            self = .string(text)
        } else if let data = try? PropertyListSerialization.data(fromPropertyList: [value], format: .binary, options: 0) {
            self = .other(data)
        } else {
            return nil
        }
    }

    public var propertyList: Any? {
        switch self {
        case let .bool(value): value
        case let .int(value): value
        case let .double(value): value
        case let .string(value): value
        case let .other(data): (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any])?.first
        }
    }

    /// Whether a stored value means the same thing. Values written by hand vary: `-bool true`, `1` and `YES` are one.
    public func means(_ stored: TweakValue?) -> Bool {
        guard let stored else { return false }
        if self == stored { return true }
        guard let left = number, let right = stored.number else { return false }
        return abs(left - right) < 0.0001
    }

    private var number: Double? {
        switch self {
        case let .bool(value): value ? 1 : 0
        case let .int(value): Double(value)
        case let .double(value): value
        case let .string(text):
            switch text.lowercased() {
            case "yes", "true": 1
            case "no", "false": 0
            default: Double(text)
            }
        case .other: nil
        }
    }

    /// As `defaults write` takes it.
    var arguments: String {
        switch self {
        case let .bool(value): "-bool \(value)"
        case let .int(value): "-int \(value)"
        case let .double(value): "-float \(value)"
        case let .string(value): "-string \(value)"
        case .other: ""
        }
    }
}

public struct PreferenceKey: Codable, Hashable, Sendable {
    public static let global = "NSGlobalDomain"

    public let domain: String
    public let key: String
    /// Stored for this Mac only, as `defaults -currentHost` does.
    public let currentHost: Bool

    public init(_ domain: String, _ key: String, currentHost: Bool = false) {
        self.domain = domain
        self.key = key
        self.currentHost = currentHost
    }

    /// The same change as a Terminal command. Nil deletes the key.
    public func command(_ value: TweakValue?) -> String {
        let host = currentHost ? "-currentHost " : ""
        guard let value else { return "defaults \(host)delete \(domain) \(key)" }
        return "defaults \(host)write \(domain) \(key) \(value.arguments)"
    }
}

public protocol PreferenceStoring: Sendable {
    func value(_ key: PreferenceKey) -> TweakValue?
    /// Nil removes the key. Returns whether the store then holds what was asked for.
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool
    /// Set by a configuration profile, so the user cannot change it.
    func isManaged(_ key: PreferenceKey) -> Bool
}

/// What a preference was before a tweak changed it. A nil value means it was not set at all.
public struct TweakOriginal: Codable, Hashable, Sendable {
    public let value: TweakValue?

    public init(value: TweakValue?) {
        self.value = value
    }
}

public enum TweakSelection: Hashable, Sendable {
    /// Index into `Tweak.options`. 0 is always the macOS default.
    case option(Int)
    /// Set, but to a value none of the options has.
    case custom
    case managed
}

/// Applies and undoes tweaks. The state shown always comes from the system, never from memory, and every first change
/// records what was there before, so undoing gives back exactly that and not merely the default.
public enum TweakEngine {
    public static func selection(of tweak: Tweak, in store: any PreferenceStoring) -> TweakSelection {
        if tweak.keys.contains(where: store.isManaged) { return .managed }
        let current = tweak.keys.map(store.value)
        for index in tweak.options.indices.dropFirst() {
            let matches = zip(tweak.options[index].values, current).allSatisfy { wanted, stored in
                wanted.map { $0.means(stored) } ?? (stored == nil)
            }
            if matches { return .option(index) }
        }
        if current.allSatisfy({ $0 == nil }) { return .option(0) }
        // A switch is either on or off. Only a list of choices has room for a value of the user's own.
        return tweak.isSwitch ? .option(0) : .custom
    }

    /// Notes what every key holds now, before `option` is written. Nothing to note if they all hold the wanted values
    /// already, or if a switch is turned off, which puts the record back instead. False if the change is not allowed.
    @discardableResult
    public static func record(
        _ option: Int, of tweak: Tweak, in store: any PreferenceStoring, originals: inout [PreferenceKey: TweakOriginal]
    ) -> Bool {
        guard tweak.options.indices.contains(option), !tweak.keys.contains(where: store.isManaged) else { return false }
        if option == 0, tweak.isSwitch { return true }
        let current = tweak.keys.map(store.value)
        let holdsWanted = zip(tweak.options[option].values, current).allSatisfy { wanted, stored in
            wanted.map { $0.means(stored) } ?? (stored == nil)
        }
        guard !holdsWanted else { return true }
        for (key, value) in zip(tweak.keys, current) where originals[key] == nil {
            originals[key] = TweakOriginal(value: value)
        }
        return true
    }

    /// Returns false if any key did not take the new value. Turning a switch off is the same as undoing it; the default
    /// of a list is a choice like any other, which deletes the keys.
    @discardableResult
    public static func apply(
        _ option: Int, of tweak: Tweak, in store: any PreferenceStoring, originals: inout [PreferenceKey: TweakOriginal]
    ) -> Bool {
        if option == 0, tweak.isSwitch { return undo(tweak, in: store, originals: &originals) }
        guard record(option, of: tweak, in: store, originals: &originals) else { return false }
        var succeeded = true
        for (key, wanted) in zip(tweak.keys, tweak.options[option].values) where store.value(key) != wanted {
            succeeded = store.set(key, to: wanted) && succeeded
        }
        // Back where it started, or never moved: there is nothing left to undo.
        if tweak.keys.allSatisfy({ key in originals[key].map { $0.value == store.value(key) } ?? true }) {
            for key in tweak.keys { originals[key] = nil }
        }
        return succeeded
    }

    /// Puts back exactly what was recorded. A key without a record is deleted. A record stays until its write succeeded,
    /// so that a refused undo can be tried again.
    @discardableResult
    public static func undo(
        _ tweak: Tweak, in store: any PreferenceStoring, originals: inout [PreferenceKey: TweakOriginal]
    ) -> Bool {
        guard !tweak.keys.contains(where: store.isManaged) else { return false }
        var succeeded = true
        for key in tweak.keys {
            let wanted = originals[key]?.value
            if store.value(key) == wanted || store.set(key, to: wanted) {
                originals[key] = nil
            } else {
                succeeded = false
            }
        }
        return succeeded
    }

    /// Tweaks changed through this app, by the record of what was there before.
    public static func changed(_ tweaks: [Tweak], originals: [PreferenceKey: TweakOriginal]) -> [Tweak] {
        tweaks.filter { $0.keys.contains { originals[$0] != nil } }
    }
}

/// The user's real preferences, through the same service `defaults` uses.
public struct SystemPreferences: PreferenceStoring {
    public init() {}

    private func application(_ key: PreferenceKey) -> CFString {
        key.domain == PreferenceKey.global ? kCFPreferencesAnyApplication : key.domain as CFString
    }

    private func host(_ key: PreferenceKey) -> CFString {
        key.currentHost ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost
    }

    public func value(_ key: PreferenceKey) -> TweakValue? {
        CFPreferencesSynchronize(application(key), kCFPreferencesCurrentUser, host(key))
        return TweakValue(propertyList: CFPreferencesCopyValue(key.key as CFString, application(key), kCFPreferencesCurrentUser, host(key)))
    }

    public func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool {
        CFPreferencesSetValue(key.key as CFString, value?.propertyList as CFPropertyList?, application(key), kCFPreferencesCurrentUser, host(key))
        guard CFPreferencesSynchronize(application(key), kCFPreferencesCurrentUser, host(key)) else { return false }
        return self.value(key) == value
    }

    public func isManaged(_ key: PreferenceKey) -> Bool {
        CFPreferencesAppValueIsForced(key.key as CFString, application(key))
    }
}
