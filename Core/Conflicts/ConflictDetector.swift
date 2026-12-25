import Darwin
import Foundation

public struct KnownTool: Hashable, Sendable {
    public let name: String
    /// launchd labels. The first is the one to show.
    public let labels: [String]
    /// What its helper is called as a process, if not like the label.
    public let processes: [String]
    public let controls: Set<ControlArea>
    /// False for a helper that is always there, whether or not its owner uses it for control. That is worth a notice, but
    /// blocking would shut out everyone who only looks at temperatures with that tool.
    public let blocksWhileRunning: Bool

    public init(name: String, labels: [String], processes: [String]? = nil, controls: Set<ControlArea>, blocksWhileRunning: Bool = true) {
        self.name = name
        self.labels = labels
        self.processes = processes ?? labels
        self.controls = controls
        self.blocksWhileRunning = blocksWhileRunning
    }

    public init(name: String, label: String, controls: Set<ControlArea>) {
        self.init(name: name, labels: [label], controls: controls)
    }

    public var label: String { labels.first ?? name }
}

public enum ControlArea: Hashable, Sendable {
    case fans
    case charging
}

public struct ToolConflict: Hashable, Sendable {
    public let tool: KnownTool
    public let isRunning: Bool

    public init(tool: KnownTool, isRunning: Bool) {
        self.tool = tool
        self.isRunning = isRunning
    }

    /// What to know about a tool that does not block control but could get in its way. Nil for one that blocks.
    public var notice: String? {
        guard !(isRunning && tool.blocksWhileRunning) else { return nil }
        let subject = tool.controls == [.charging] ? "charging" : tool.controls == [.fans] ? "the fans" : "the fans and charging"
        return "\(tool.name) can control \(subject) too. Use only one app for that at a time."
    }
}

/// Finds known third-party helpers by launchd label and process name. The list cannot be complete. A fan that is already
/// in manual mode, and read-back mismatches in the helper, catch the rest.
public enum ConflictDetector {
    public static let knownTools = [
        KnownTool(name: "Macs Fan Control", label: "com.crystalidea.macsfancontrol.smcwrite", controls: [.fans]),
        KnownTool(name: "TG Pro", label: "com.tunabellysoftware.TGFanHelper", controls: [.fans]),
        KnownTool(name: "Vorssaint", label: "com.vorssaint.utils.fan-control", controls: [.fans]),
        KnownTool(name: "Stats", labels: ["eu.exelban.Stats.SMC.Helper"], controls: [.fans], blocksWhileRunning: false),
        KnownTool(name: "iStat Menus", labels: ["com.bjango.istatmenus.fans"], controls: [.fans], blocksWhileRunning: false),
        KnownTool(
            name: "Sensei", labels: ["org.cindori.SenseiDaemon", "org.cindori.SenseiHelper", "org.cindori.SenseiTool"],
            controls: [.fans], blocksWhileRunning: false
        ),
        KnownTool(name: "AlDente", label: "com.apphousekitchen.aldente-pro.helper", controls: [.charging]),
        KnownTool(name: "batt", labels: ["cc.chlc.batt"], processes: ["batt"], controls: [.charging]),
        KnownTool(name: "BatFi", labels: ["software.micropixels.BatFi.Helper"], processes: ["BatFiHelper"], controls: [.charging]),
        KnownTool(name: "Battery Toolkit", label: "me.mhaeuser.BatteryToolkit", controls: [.charging]),
        KnownTool(name: "battery", label: "co.palokaj.battery", controls: [.charging])
    ]

    /// What is installed or running now. The list of processes is read once for all tools.
    public static func detect() -> [ToolConflict] {
        let running = rootProcessNames()
        return detect(isRunning: { running.contains($0) })
    }

    /// `isInstalled` is asked for labels, `isRunning` for process names.
    public static func detect(
        tools: [KnownTool] = knownTools,
        isInstalled: (String) -> Bool = { label in
            FileManager.default.fileExists(atPath: "/Library/LaunchDaemons/\(label).plist")
                || FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/\(label)")
        },
        isRunning: (String) -> Bool
    ) -> [ToolConflict] {
        tools.compactMap { tool in
            let running = tool.processes.contains(where: isRunning)
            guard running || tool.labels.contains(where: isInstalled) else { return nil }
            return ToolConflict(tool: tool, isRunning: running)
        }
    }

    /// A running writer blocks control. An installed but idle helper, or one that only might write, is a notice.
    public static func blocker(in conflicts: [ToolConflict], area: ControlArea) -> KnownTool? {
        conflicts.first { $0.isRunning && $0.tool.blocksWhileRunning && $0.tool.controls.contains(area) }?.tool
    }

    /// Names of the programs that run as root. Only root can write to the hardware, and names are easy to share: any program
    /// a user starts could be called `batt`, and would switch this helper's control off.
    public static func rootProcessNames() -> Set<String> {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        count = pids.withUnsafeMutableBufferPointer { proc_listallpids($0.baseAddress, Int32($0.count) * Int32(MemoryLayout<pid_t>.stride)) }
        guard count > 0 else { return [] }
        var names: Set<String> = []
        var buffer = [UInt8](repeating: 0, count: 4096)
        var info = proc_bsdshortinfo()
        let infoSize = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        for pid in pids.prefix(Int(count)) {
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, infoSize) == infoSize, info.pbsi_uid == 0 else { continue }
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(length)), as: UTF8.self)
            names.insert(path.split(separator: "/").last.map(String.init) ?? path)
        }
        return names
    }
}
