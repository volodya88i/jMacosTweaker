import Foundation

/// Work macOS does on its own that is known to warm a Mac. The names belong to programs shipped with macOS.
public enum SystemTask: String, Codable, Hashable, Sendable, CaseIterable {
    case indexing
    case photos
    case backup
    case update
    case security
    case cloud
    case screen
    /// `kernel_task` rises when macOS itself holds the processor back to let it cool.
    case throttling

    public init?(process name: String) {
        guard let task = Self.names.first(where: { entry in entry.prefixes.contains { name.hasPrefix($0) } })?.task else { return nil }
        self = task
    }

    /// True for work that ends by itself, so there is nothing to do but wait.
    public var endsByItself: Bool {
        switch self {
        case .indexing, .photos, .backup, .update, .security, .cloud: true
        case .screen, .throttling: false
        }
    }

    private static let names: [(task: SystemTask, prefixes: [String])] = [
        (.indexing, ["mds", "mdworker", "mdbulkimport", "corespotlightd", "spotlightknowledged", "managedcorespotlightd"]),
        (.photos, ["photoanalysisd", "mediaanalysisd", "photolibraryd"]),
        (.backup, ["backupd"]),
        (.update, ["softwareupdated", "com.apple.MobileSoftwareUpdate", "UpdateBrainService", "installd", "system_installd"]),
        (.security, ["XProtect", "syspolicyd", "trustd"]),
        (.cloud, ["cloudd", "bird", "fileproviderd"]),
        (.screen, ["WindowServer"]),
        (.throttling, ["kernel_task"]),
    ]
}

/// One row of `ps`, which is allowed to see processes of the system.
public struct SystemLoad: Hashable, Sendable {
    public let name: String
    /// 1 means one full core, averaged by the kernel over up to a minute.
    public let cpu: Double

    public init(name: String, cpu: Double) {
        self.name = name
        self.cpu = cpu
    }

    /// Lines such as " 87.3 mds_stores". The Mac's locale does not matter, because `ps` is started with an empty one.
    public static func parse(_ text: String) -> [SystemLoad] {
        text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2, let percent = Double(parts[0]), percent >= 0 else { return nil }
            return SystemLoad(name: parts[1].trimmingCharacters(in: .whitespaces), cpu: percent / 100)
        }
    }

    /// Without root this app cannot read the counters of system processes. `/bin/ps` can, but one look costs 100 ms, so
    /// it is asked only while the Mac is warm and no app explains it. Blocks until `ps` ends.
    public static func look() -> [SystemLoad] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pcpu=,comm="]
        process.environment = [:]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }
}
