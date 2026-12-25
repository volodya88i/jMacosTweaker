import Darwin
import Foundation
import IOKit

/// Bytes per second in both directions: download and upload, or read and write.
public struct ThroughputSnapshot: Hashable, Sendable {
    public let incoming: Double
    public let outgoing: Double

    public init(incoming: Double, outgoing: Double) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    public var total: Double { incoming + outgoing }
}

public protocol ThroughputReading: Sendable {
    /// Nil on the first call, because a rate needs two samples.
    func sample() -> ThroughputSnapshot?
}

public enum ThroughputMath {
    /// Counters only rise, so a smaller value means a reset, or a device or interface that went away. That is not traffic.
    public static func rate(new: UInt64, old: UInt64, seconds: TimeInterval) -> Double {
        guard seconds > 0, new >= old else { return 0 }
        return Double(new - old) / seconds
    }

    /// Bytes per interface since the last sample, in one figure for all of them. An interface that is new, or whose
    /// counter started over because the adapter was plugged in again, adds nothing this time.
    static func rate(new: [String: UInt64], old: [String: UInt64], seconds: TimeInterval) -> Double {
        new.reduce(0) { sum, entry in sum + (old[entry.key].map { rate(new: entry.value, old: $0, seconds: seconds) } ?? 0) }
    }

    /// Physical interfaces only. Tunnels and peer-to-peer links carry traffic already counted on a real interface.
    public static func isCountedInterface(_ name: String) -> Bool {
        name.hasPrefix("en")
    }
}

/// Reads the 64-bit counters. The ones from `getifaddrs` have 32 bits and wrap, which cannot be told from a restart.
public final class NetworkReader: ThroughputReading, @unchecked Sendable {
    private let lock = NSLock()
    private var previous: (incoming: [String: UInt64], outgoing: [String: UInt64]) = ([:], [:])
    private var lastTime: TimeInterval?

    public init() {}

    public func sample() -> ThroughputSnapshot? {
        guard let current = Self.counters() else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            defer {
                previous = current
                lastTime = now
            }
            guard let lastTime, now > lastTime else { return nil }
            let seconds = now - lastTime
            return ThroughputSnapshot(
                incoming: ThroughputMath.rate(new: current.incoming, old: previous.incoming, seconds: seconds),
                outgoing: ThroughputMath.rate(new: current.outgoing, old: previous.outgoing, seconds: seconds)
            )
        }
    }

    private static func counters() -> (incoming: [String: UInt64], outgoing: [String: UInt64])? {
        var request = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&request, UInt32(request.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        // An interface can appear between the two calls.
        size += 4096
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&request, UInt32(request.count), &buffer, &size, nil, 0) == 0 else { return nil }
        var incoming: [String: UInt64] = [:], outgoing: [String: UInt64] = [:]
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                defer { offset += Int(header.ifm_msglen) }
                guard Int32(header.ifm_type) == RTM_IFINFO2, header.ifm_flags & IFF_UP != 0,
                      offset + MemoryLayout<if_msghdr2>.size <= size else { continue }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                guard if_indextoname(UInt32(message.ifm_index), &name) != nil else { continue }
                let interface = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                guard ThroughputMath.isCountedInterface(interface) else { continue }
                incoming[interface] = message.ifm_data.ifi_ibytes
                outgoing[interface] = message.ifm_data.ifi_obytes
            }
        }
        return (incoming, outgoing)
    }
}

public final class DiskReader: ThroughputReading, @unchecked Sendable {
    private let lock = NSLock()
    private var previous: (read: UInt64, written: UInt64)?
    private var lastTime: TimeInterval?

    public init() {}

    public func sample() -> ThroughputSnapshot? {
        guard let current = Self.totals() else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            defer {
                previous = current
                lastTime = now
            }
            guard let previous, let lastTime else { return nil }
            let seconds = now - lastTime
            return ThroughputSnapshot(
                incoming: ThroughputMath.rate(new: current.read, old: previous.read, seconds: seconds),
                outgoing: ThroughputMath.rate(new: current.written, old: previous.written, seconds: seconds)
            )
        }
    }

    private static func totals() -> (read: UInt64, written: UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0, found = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let statistics = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            read += (statistics["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (statistics["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            found = true
        }
        return found ? (read, written) : nil
    }
}
