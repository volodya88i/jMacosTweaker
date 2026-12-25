import Core
import Foundation

/// The two places a preference of root can be kept in. macOS uses one of them; which one is not documented.
public enum LimitScope: CaseIterable, Sendable {
    case anyHost
    case currentHost
}

/// macOS's own charge limit, as far as the helper touches it.
public protocol ChargeLimitPort: Sendable {
    /// 0 off, 1 on, 2 on but charging to 100% once. Nil if macOS did not answer.
    func state() -> Int?
    /// The supported way, for 80 to 100. It also switches the limit on.
    func setSupported(_ limit: Int) -> Bool
    func switchOff() -> Bool
    func stored(_ scope: LimitScope) -> Int?
    func store(_ limit: Int, _ scope: LimitScope) -> Bool
    /// Tells macOS to read its preferences again.
    func announce() -> Bool
}

/// What has to be put back, written before anything is changed.
public struct ChargeLimitRecord: Codable, Equatable, Sendable {
    public var limit: Int
    /// The limit before ours, from 80 to 100. Nil if there was none.
    public var previous: Int?

    public init(limit: Int, previous: Int?) {
        self.limit = limit
        self.previous = previous
    }
}

/// Sets a limit below 80% and takes it back. It never waits: macOS can take a minute to act, and the app watches that.
public struct LowChargeLimitControl: Sendable {
    private let port: any ChargeLimitPort
    private let store: any KeyValueStore

    public init(port: any ChargeLimitPort, store: any KeyValueStore) {
        self.port = port
        self.store = store
    }

    /// Returns what went wrong, or nil.
    public func apply(_ limit: Int) -> String? {
        guard LowChargeLimit.range.contains(limit) else { return "This charge limit is outside the allowed range." }
        guard let state = port.state() else { return "macOS did not answer about its charge limit." }
        let old = store.load(ChargeLimitRecord.self)
        let now = state == 0 ? nil : stored()
        let isOurs = old != nil && old?.limit == now
        if let now, !isOurs, now < LowChargeLimit.lowestSupported {
            return "Another app has set a charge limit of \(now)%. Remove it there first."
        }
        let record = ChargeLimitRecord(limit: limit, previous: isOurs ? old?.previous : now)
        guard store.save(record) else { return "The earlier limit could not be recorded, so nothing was changed." }

        // The supported way first. macOS replaces the first number it ever finds by 80, notes that a limit was set, and
        // shows where it keeps the number.
        if state != 1 || stored() == nil, !port.setSupported(LowChargeLimit.lowestSupported) {
            if isOurs, let old { _ = store.save(old) } else { store.remove() }
            return "macOS did not accept a charge limit."
        }
        let scopes = LimitScope.allCases.filter { port.stored($0) != nil }
        guard !scopes.isEmpty, scopes.allSatisfy({ port.store(limit, $0) && port.stored($0) == limit }), port.announce() else {
            let restored = putBack(record.previous)
            if restored { store.remove() }
            return restored ? "macOS did not take the charge limit. The earlier one is back."
                : "macOS did not take the charge limit. Check it in System Settings, under Battery."
        }
        return nil
    }

    /// Puts the earlier limit back, unless someone has chosen another one since. Returns what went wrong, or nil.
    public func undo() -> String? {
        guard let record = store.load(ChargeLimitRecord.self) else { return nil }
        guard let state = port.state() else { return "macOS did not answer about its charge limit." }
        if state != 0, stored() == record.limit, !putBack(record.previous) {
            return "The charge limit could not be put back. Check it in System Settings, under Battery."
        }
        store.remove()
        return nil
    }

    private func stored() -> Int? { LimitScope.allCases.compactMap(port.stored).min() }

    private func putBack(_ previous: Int?) -> Bool {
        guard let previous else { return port.switchOff() && port.state() == 0 }
        return port.setSupported(previous) && stored() == previous
    }
}
