import Foundation
import IOKit

/// GPU utilization from `IOAccelerator` `PerformanceStatistics`. Intel Macs can have two GPUs, and an external one can
/// come and go, so all of them are looked up on every read. The busiest one is reported.
public final class GPUReader: GPUReading, @unchecked Sendable {
    public init?() {
        guard Self.accelerators({ _ in true }).contains(true) else { return nil }
    }

    public func sample() -> GPUSnapshot? {
        Self.busiest(Self.accelerators { service in
            IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] ?? [:]
        })
    }

    private static func accelerators<T>(_ body: (io_registry_entry_t) -> T) -> [T] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [T] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            result.append(body(service))
        }
        return result
    }

    static func busiest(_ statistics: [[String: Any]]) -> GPUSnapshot? {
        statistics.compactMap(parse).max { $0.device < $1.device }
    }

    public static func parse(_ statistics: [String: Any]) -> GPUSnapshot? {
        func fraction(_ key: String) -> Double? {
            guard let value = (statistics[key] as? NSNumber)?.doubleValue, value >= 0, value <= 100 else { return nil }
            return value / 100
        }
        // AMD's driver uses the second name.
        guard let device = fraction("Device Utilization %") ?? fraction("GPU Activity(%)") else { return nil }
        return GPUSnapshot(device: device, renderer: fraction("Renderer Utilization %"), tiler: fraction("Tiler Utilization %"))
    }
}
