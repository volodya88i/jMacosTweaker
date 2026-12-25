import Foundation
import Shared

/// Energy modes through `pmset`, the tool macOS ships for them. Reading needs no rights; only the helper can change them.
public enum EnergyControl {
    public static let tool = "/usr/bin/pmset"

    public struct State: Hashable, Sendable {
        public var modes: [PowerSource: EnergyMode] = [:]
        public var supportsHighPower = false

        public init() {}

        public var isSupported: Bool { !modes.isEmpty }
    }

    /// Reads `pmset -g custom` and `pmset -g cap`. Macs with a high power mode store `powermode`, others `lowpowermode`.
    public static func parse(custom: String, capabilities: String) -> State {
        var state = State()
        var source: PowerSource?
        for line in custom.split(separator: "\n") {
            // A header starts at the edge, its settings are indented. With a UPS there is a third block, "UPS Power:".
            if line.first?.isWhitespace == false {
                source = line.hasPrefix("Battery Power") ? .battery : line.hasPrefix("AC Power") ? .adapter : nil
                continue
            }
            let words = line.split(whereSeparator: \.isWhitespace)
            guard let source, words.count == 2, words[0] == "powermode" || words[0] == "lowpowermode",
                  let mode = Int(words[1]).flatMap(EnergyMode.init) else { continue }
            state.modes[source] = mode
        }
        state.supportsHighPower = capabilities.contains("highpowermode")
        return state
    }

    static func arguments(_ request: EnergyRequest, supportsHighPower: Bool) -> [String]? {
        guard supportsHighPower || request.mode != .highPower else { return nil }
        return [request.source == .battery ? "-b" : "-c", supportsHighPower ? "powermode" : "lowpowermode", "\(request.mode.rawValue)"]
    }

    public static func read(run: ([String]) -> String?) -> State {
        parse(custom: run(["-g", "custom"]) ?? "", capabilities: run(["-g", "cap"]) ?? "")
    }

    /// Returns what went wrong, or nil. The mode is read back, because `pmset` can exit cleanly without applying anything.
    public static func apply(_ request: EnergyRequest, run: ([String]) -> String?) -> String? {
        let before = read(run: run)
        guard before.modes[request.source] != nil else { return "This Mac has no energy modes." }
        guard let arguments = arguments(request, supportsHighPower: before.supportsHighPower) else {
            return "This Mac has no High Power mode."
        }
        guard run(arguments) != nil else { return "macOS did not accept the energy mode." }
        guard read(run: run).modes[request.source] == request.mode else { return "macOS did not apply the energy mode." }
        return nil
    }
}

public enum PowerTool {
    /// Output of `pmset`, or nil if it failed. A fixed path and an empty environment: the helper calls this as root.
    public static func run(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: EnergyControl.tool)
        process.arguments = arguments
        process.environment = [:]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
