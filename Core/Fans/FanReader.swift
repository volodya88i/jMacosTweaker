import Foundation

public struct FanSnapshot: Hashable, Sendable {
    public let index: Int
    public let actualRPM: Double
    public let minimumRPM: Double
    public let maximumRPM: Double
    public let targetRPM: Double?
    /// Raw mode value. Meanings are UNVERIFIED on this hardware, so it is shown only in diagnostics.
    public let mode: Int?

    public init(index: Int, actualRPM: Double, minimumRPM: Double, maximumRPM: Double, targetRPM: Double?, mode: Int?) {
        self.index = index
        self.actualRPM = actualRPM
        self.minimumRPM = minimumRPM
        self.maximumRPM = maximumRPM
        self.targetRPM = targetRPM
        self.mode = mode
    }
}

public protocol FanReading: Sendable {
    /// Number of fans found at start. Zero hides all fan UI.
    var fanCount: Int { get }
    func sample() -> [FanSnapshot]
}

/// SMC key names per fan index. The pattern was verified by enumeration on Mac16,8.
public enum FanKeys {
    public static let count: SMCKey = "FNum"

    private static func key(_ index: Int, _ suffix: String) -> SMCKey {
        SMCKey(string: "F\(index)\(suffix)") ?? "F0Ac"
    }

    public static func actual(_ index: Int) -> SMCKey { key(index, "Ac") }
    public static func minimum(_ index: Int) -> SMCKey { key(index, "Mn") }
    public static func maximum(_ index: Int) -> SMCKey { key(index, "Mx") }
    public static func target(_ index: Int) -> SMCKey { key(index, "Tg") }
    public static func mode(_ index: Int) -> SMCKey { key(index, "Md") }

    /// The mode key is spelled `F0md` on the M4 Max Mac Studio and on every Mac with an M5 or later. The spelling follows the
    /// machine, not the chip, so it can only be found by looking.
    public static func modeSpellings(_ index: Int) -> [SMCKey] { [mode(index), key(index, "md")] }
}

public final class FanReader: FanReading, @unchecked Sendable {
    private let smc: any SMCReading
    public let fanCount: Int
    /// How many fans the Mac says it has. More than `fanCount` if one of them reports limits that cannot be real.
    public let reportedCount: Int
    /// Limits are hardware constants, cached after the first read.
    public let limits: [(index: Int, minimum: Double, maximum: Double)]
    private let modeKeys: [Int: SMCKey]

    public init(smc: any SMCReading) {
        self.smc = smc
        var found: [(index: Int, minimum: Double, maximum: Double)] = []
        var modes: [Int: SMCKey] = [:]
        reportedCount = min(max(Int(smc.number(FanKeys.count) ?? 0), 0), 10)
        for index in 0..<reportedCount {
            guard let minimum = smc.number(FanKeys.minimum(index)),
                  let maximum = smc.number(FanKeys.maximum(index)),
                  minimum >= 0, maximum > minimum, maximum < 30000 else { continue }
            found.append((index, minimum, maximum))
            modes[index] = FanKeys.modeSpellings(index).first { smc.number($0) != nil } ?? FanKeys.mode(index)
        }
        limits = found
        modeKeys = modes
        fanCount = found.count
    }

    public func sample() -> [FanSnapshot] {
        limits.compactMap { limit in
            let index = limit.index
            guard let actual = smc.number(FanKeys.actual(index)), actual >= 0, actual < 30000 else { return nil }
            return FanSnapshot(
                index: index,
                actualRPM: actual,
                minimumRPM: limit.minimum,
                maximumRPM: limit.maximum,
                targetRPM: smc.number(FanKeys.target(index)),
                mode: modeKeys[index].flatMap { smc.number($0) }.map { Int($0) }
            )
        }
    }
}
