import Darwin
import Foundation
import IOKit

public enum HIDSensorKind: Sendable, CaseIterable {
    case temperature
    case current
    case voltage

    var usagePage: Int { self == .temperature ? 0xFF00 : 0xFF08 }
    var usage: Int {
        switch self {
        case .temperature: 5
        case .current: 2
        case .voltage: 3
        }
    }

    var eventType: Int64 {
        switch self {
        case .temperature: 15
        case .current: 13
        case .voltage: 12
        }
    }
}

/// One HID service. The ordinal distinguishes services that share a name.
public struct HIDServiceName: Hashable, Sendable {
    public let name: String
    public let ordinal: Int

    public var identity: String { "\(name)#\(ordinal)" }
}

public struct HIDServiceReading: Sendable {
    public let service: HIDServiceName
    public let value: Double
}

public protocol HIDSensorReading: Sendable {
    /// Every service of this kind, without reading any of them.
    func services(kind: HIDSensorKind) -> [HIDServiceName]
    /// - Parameter identities: which services to read; nil reads all of them.
    func read(kind: HIDSensorKind, identities: Set<String>?) -> [HIDServiceReading]
}

/// Decides when to look for HID services again. macOS replaces some of them, for example when a driver restarts after
/// sleep. The new service has the old name, and the old handle stays silent for good.
struct HIDSearch {
    static let retry: TimeInterval = 10
    static let missLimit = 3

    private var searchedAt: TimeInterval?
    private var sleptThen: TimeInterval = 0

    /// - Parameters:
    ///   - slept: how long the Mac has slept since it started.
    ///   - lost: a service that used to report has been silent for `missLimit` reads.
    mutating func isDue(now: TimeInterval, slept: TimeInterval, isEmpty: Bool, lost: Bool) -> Bool {
        if let searchedAt {
            guard now - searchedAt >= Self.retry, isEmpty || lost || slept > sleptThen + 1 else { return false }
        }
        searchedAt = now
        sleptThen = slept
        return true
    }

    /// Numbers services that share a name. One that was known keeps its number, so a pinned sensor stays the same sensor,
    /// and a new one takes the number of the one it replaced.
    static func number(_ found: [(id: UInt64, name: String)], known: [UInt64: Int]) -> [Int] {
        var taken: [String: Set<Int>] = [:]
        for service in found { if let ordinal = known[service.id] { taken[service.name, default: []].insert(ordinal) } }
        return found.map { service in
            if let ordinal = known[service.id] { return ordinal }
            var free = 0
            while taken[service.name]?.contains(free) == true { free += 1 }
            taken[service.name, default: []].insert(free)
            return free
        }
    }
}

/// Private IOHIDEventSystem API, resolved at runtime so a missing symbol degrades instead of failing to launch.
/// Service handles are cached per kind until `HIDSearch` asks for a new search. Reads return raw values, and filtering is
/// the catalog's job.
public final class HIDSensorClient: HIDSensorReading, @unchecked Sendable {
    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, Int32) -> Double
    private typealias RegistryID = @convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?

    private struct Service {
        let handle: CFTypeRef
        let id: UInt64
        let name: HIDServiceName
        let identity: String
        var hasReported = false
        var misses = 0

        var isLost: Bool { hasReported && misses >= HIDSearch.missLimit }
    }

    private let client: CFTypeRef
    private let setMatching: SetMatching
    private let copyServices: CopyServices
    private let copyProperty: CopyProperty
    private let copyEvent: CopyEvent
    private let floatValue: FloatValue
    private let registryID: RegistryID?
    private let lock = NSLock()
    private var known: [HIDSensorKind: [Service]] = [:]
    private var searches: [HIDSensorKind: HIDSearch] = [:]

    public init?() {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", as: Create.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", as: SetMatching.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", as: CopyServices.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", as: CopyProperty.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", as: CopyEvent.self),
              let floatValue = symbol("IOHIDEventGetFloatValue", as: FloatValue.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.floatValue = floatValue
        registryID = symbol("IOHIDServiceClientGetRegistryID", as: RegistryID.self)
    }

    public func services(kind: HIDSensorKind) -> [HIDServiceName] {
        lock.withLock {
            refresh(kind)
            return known[kind, default: []].map(\.name)
        }
    }

    public func read(kind: HIDSensorKind, identities: Set<String>?) -> [HIDServiceReading] {
        lock.withLock {
            refresh(kind)
            var list = known[kind, default: []]
            var result: [HIDServiceReading] = []
            result.reserveCapacity(identities?.count ?? list.count)
            for index in list.indices {
                if let identities, !identities.contains(list[index].identity) { continue }
                guard let event = copyEvent(list[index].handle, kind.eventType, 0, 0)?.takeRetainedValue() else {
                    list[index].misses += 1
                    continue
                }
                list[index].misses = 0
                list[index].hasReported = true
                result.append(HIDServiceReading(service: list[index].name, value: floatValue(event, Int32(kind.eventType << 16))))
            }
            known[kind] = list
            return result
        }
    }

    /// Searches at first use, and again when the services may have changed.
    private func refresh(_ kind: HIDSensorKind) {
        let uptime = clock_gettime_nsec_np(CLOCK_UPTIME_RAW), withSleep = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let list = known[kind, default: []]
        guard searches[kind, default: HIDSearch()].isDue(
            now: Double(uptime) / 1e9, slept: Double(withSleep) / 1e9 - Double(uptime) / 1e9, isEmpty: list.isEmpty, lost: list.contains(where: \.isLost)
        ) else { return }
        known[kind] = discover(kind, known: Dictionary(list.map { ($0.id, $0.name.ordinal) }, uniquingKeysWith: { first, _ in first }))
    }

    private func discover(_ kind: HIDSensorKind, known: [UInt64: Int]) -> [Service] {
        let matching = ["PrimaryUsagePage": kind.usagePage, "PrimaryUsage": kind.usage] as CFDictionary
        _ = setMatching(client, matching)
        guard let handles = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] else { return [] }
        let found = handles.enumerated().map { index, handle in
            (
                // Without a registry ID the position has to do.
                id: (registryID?(handle)?.takeUnretainedValue() as? NSNumber)?.uint64Value ?? UInt64(index),
                name: (copyProperty(handle, "Product" as CFString)?.takeRetainedValue() as? String) ?? "Unnamed"
            )
        }
        return zip(handles, zip(found, HIDSearch.number(found, known: known))).map { handle, service in
            let name = HIDServiceName(name: service.0.name, ordinal: service.1)
            return Service(handle: handle, id: service.0.id, name: name, identity: name.identity)
        }.sorted { ($0.name.name, $0.name.ordinal) < ($1.name.name, $1.name.ordinal) }
    }
}
