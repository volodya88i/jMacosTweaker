import Core
import Foundation
import Shared

/// The raw writer, implemented only in the helper target. It reaches hardware only through `WritePlan` steps, and
/// refuses any key outside `KeyWhitelist`.
public protocol SMCPort: Sendable {
    func info(_ key: SMCKey) -> SMCKeyInfo?
    func read(_ key: SMCKey) -> Double?
    func write(_ key: SMCKey, _ bytes: [UInt8]) -> Bool
}

/// The only keys this software can ever write: the unlock, the charge key, and the mode and target of the fans this Mac
/// really has, in the spelling it uses. Found by reading. A test fails if anything else is reachable.
public struct KeyWhitelist: Equatable, Sendable {
    public static let unlock: SMCKey = "Ftst"
    /// Candidate for charge inhibition. UNVERIFIED: the older keys do not exist on the tested Mac.
    public static let chargeInhibit: SMCKey = "CHIE"

    /// The mode key of each fan. A fan without a usable one is missing here and is never written.
    public let modes: [Int: SMCKey]
    /// Some Macs refuse manual mode until this key is set, others do not have it.
    public let hasUnlock: Bool

    public init(port: any SMCPort, fans: some Sequence<Int>) {
        var found: [Int: SMCKey] = [:]
        for fan in fans where (0...9).contains(fan) {
            found[fan] = FanKeys.modeSpellings(fan).first { key in port.info(key).map { $0.size == 1 && $0.hasWriteHint } ?? false }
        }
        modes = found
        hasUnlock = port.info(Self.unlock) != nil && port.read(Self.unlock) != nil
    }

    public func contains(_ key: SMCKey) -> Bool {
        key == Self.unlock || key == Self.chargeInhibit || modes.contains { fan, mode in key == mode || key == FanKeys.target(fan) }
    }
}

/// Mode values seen on real Macs. Any other value counts as "not manual".
public enum FanModeValue {
    public static let system = 0.0
    public static let manual = 1.0
    /// The firmware's own policy, where fans rest and can stop. It is a state, not a command: writing it does nothing.
    public static let firmware = 3.0
}

/// Closed set of operations. There is no case that carries a key.
public enum ControlWrite: Equatable, Sendable {
    case unlockFans(Bool)
    case fanMode(fan: Int, value: Double)
    case fanTarget(fan: Int, rpm: Double)
    case chargeInhibit(value: Double)

    func key(in keys: KeyWhitelist) -> SMCKey? {
        switch self {
        case .unlockFans: KeyWhitelist.unlock
        case let .fanMode(fan, _): keys.modes[fan]
        case let .fanTarget(fan, _): FanKeys.target(fan)
        case .chargeInhibit: KeyWhitelist.chargeInhibit
        }
    }

    var value: Double {
        switch self {
        case let .unlockFans(on): on ? 1 : 0
        case let .fanMode(_, value), let .fanTarget(_, value), let .chargeInhibit(value): value
        }
    }

    /// Whether a value read afterwards shows that this write worked.
    func isConfirmed(by reading: Double) -> Bool {
        switch self {
        case .fanTarget: abs(reading - value) <= 1
        // Handed back means 0, or 3 once the firmware has taken over.
        case .fanMode where value == FanModeValue.system: reading == FanModeValue.system || reading == FanModeValue.firmware
        default: abs(reading - value) <= 0.001
        }
    }
}

public enum WriteError: Error, Equatable, Sendable {
    case notWhitelisted(String)
    case unknownKey(String)
    case unencodable(String)
    case rejected(String)
    case readbackMismatch(String)
}

/// Performs one write with read-back. Bounded retries, then the caller reverts. Invariants 1, 6 and 9.
public struct VerifiedWriter: Sendable {
    public static let maxAttempts = 3
    private let port: any SMCPort
    private let keys: KeyWhitelist

    public init(port: any SMCPort, keys: KeyWhitelist) {
        self.port = port
        self.keys = keys
    }

    public func perform(_ write: ControlWrite) -> Result<Void, WriteError> {
        guard let key = write.key(in: keys), keys.contains(key) else { return .failure(.notWhitelisted("\(write)")) }
        guard let info = port.info(key) else { return .failure(.unknownKey(key.description)) }
        guard let bytes = SMCCodec.encode(write.value, info: info, key: key) else { return .failure(.unencodable(key.description)) }
        var failure = WriteError.rejected(key.description)
        for attempt in 0..<Self.maxAttempts {
            // A value can take a moment to read back as written: `Ftst` did on Mac16,8.
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.05) }
            guard port.write(key, bytes) else {
                failure = .rejected(key.description)
                continue
            }
            if let value = port.read(key), write.isConfirmed(by: value) { return .success(()) }
            failure = .readbackMismatch(key.description)
        }
        return .failure(failure)
    }

    /// One write and no retry, for steps that are expected to be refused while hardware changes state.
    /// The caller decides how long that is acceptable.
    public func attempt(_ write: ControlWrite) -> Bool {
        guard accepted(write), let key = write.key(in: keys), let value = port.read(key) else { return false }
        return write.isConfirmed(by: value)
    }

    /// Only whether the hardware accepted the write, for keys whose read-back does not echo the value.
    /// `CHIE` on Mac16,8 read 0 or 8 after writing 1. The caller must check the effect another way.
    public func accepted(_ write: ControlWrite) -> Bool {
        guard let key = write.key(in: keys), keys.contains(key), let info = port.info(key),
              let bytes = SMCCodec.encode(write.value, info: info, key: key) else { return false }
        return port.write(key, bytes)
    }
}

/// The record of what must be undone. Written before the first write that needs it. Invariant 7.
public struct RestoreJournal: Codable, Equatable, Sendable {
    /// Mode value each fan had before we touched it.
    public var originalFanModes: [Int: Double] = [:]
    public var originalUnlock: Double?
    public var originalChargeValue: Double?

    public init() {}

    public var isEmpty: Bool { originalFanModes.isEmpty && originalUnlock == nil && originalChargeValue == nil }
}

public protocol KeyValueStore: Sendable {
    func load<Value: Decodable>(_ type: Value.Type) -> Value?
    func save<Value: Encodable>(_ value: Value) -> Bool
    func remove()
}

/// Atomic JSON file, readable only by root.
public struct FileStore: KeyValueStore {
    private let path: String

    public init(path: String) {
        self.path = path
    }

    public func load<Value: Decodable>(_ type: Value.Type) -> Value? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func save<Value: Encodable>(_ value: Value) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        return chmod(path, 0o600) == 0
    }

    public func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }
}
