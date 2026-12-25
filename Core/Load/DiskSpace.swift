import Foundation

/// Room on the startup disk, as the Finder counts it: what macOS would clear by itself, such as caches, is free.
public struct DiskSpace: Hashable, Sendable {
    public let free: Int64
    public let total: Int64

    public init(free: Int64, total: Int64) {
        self.free = free
        self.total = total
    }

    public var usage: Double { total > 0 ? min(max(1 - Double(free) / Double(total), 0), 1) : 0 }

    /// Asks a system service and can take some milliseconds, so not on the main thread.
    public static func read() -> DiskSpace? {
        // A new URL each time: one keeps the values it was asked for.
        let volume = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        guard let values = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]),
              let free = values.volumeAvailableCapacityForImportantUsage, let total = values.volumeTotalCapacity, total > 0 else { return nil }
        return DiskSpace(free: free, total: Int64(total))
    }
}
