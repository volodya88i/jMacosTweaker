import Foundation

public struct CurvePoint: Codable, Hashable, Sendable {
    public var temperature: Double
    /// 0 is the fan's hardware minimum and 100 its maximum.
    public var percent: Double

    public init(temperature: Double, percent: Double) {
        self.temperature = temperature
        self.percent = percent
    }
}

public struct FanCurve: Codable, Hashable, Sendable {
    public var points: [CurvePoint]

    public init(points: [CurvePoint]) {
        self.points = points
    }
}

public enum ControlSensor: Codable, Hashable, Sendable {
    case cpuAverage
    /// The performance cores only. They power down when idle, and then the CPU average stands in.
    case performanceAverage
    case cpuHottest
    case gpu
    case ssd
    case battery
    case hottest
    /// A chosen set of sensor IDs, combined by maximum or average.
    case custom(ids: [String], useAverage: Bool)
}

public enum FanPolicy: Codable, Hashable, Sendable {
    /// System control. The default, and every failure path's destination.
    case system
    case constant(percent: Double)
    case curve(FanCurve)
    case maximum
}

/// How long a temperature must hold before a curve follows it up. Short spikes, such as a burst of work on one core,
/// are skipped. Falling temperatures are followed at once, through the ramp's own calm-down.
public enum FanResponse: String, Codable, CaseIterable, Hashable, Sendable {
    case fast, normal, calm

    /// Seconds a rise must last before fans follow it.
    public var spikeWindow: Double {
        switch self {
        case .fast: 3
        case .normal: 10
        case .calm: 30
        }
    }

    /// Fastest speed-up, in RPM per second.
    public var rampUpPerSecond: Double {
        switch self {
        case .fast: 600
        case .normal: 250
        case .calm: 100
        }
    }
}

/// The owner's overheat protection. Missing means the defaults for this chip. The helper clamps every value, and keeps a
/// last-resort hand-back to macOS that no setting removes.
public struct OverheatProtection: Codable, Hashable, Sendable {
    public var enabled: Bool
    /// CPU or GPU averaged over 10 s at or above this raises fans in steps.
    public var sustainedCelsius: Double
    /// Two CPU or GPU readings in a row at or above this send a curve to its top point at once.
    public var criticalCelsius: Double

    public static var sustainedRange: ClosedRange<Double> { ChipThermals.thisMac.sustainedRange }
    public static var criticalRange: ClosedRange<Double> { ChipThermals.thisMac.criticalRange }
    /// The critical limit sits at least this far above the sustained one.
    public static let minimumGap = 3.0
    public static var standard: OverheatProtection { ChipThermals.thisMac.standard }

    public init(enabled: Bool, sustainedCelsius: Double, criticalCelsius: Double) {
        self.enabled = enabled
        self.sustainedCelsius = sustainedCelsius
        self.criticalCelsius = criticalCelsius
    }

    /// Brings any value, from any source, back into the ranges allowed on this Mac.
    public var clamped: OverheatProtection { clamped(for: .thisMac) }

    public func clamped(for chip: ChipThermals) -> OverheatProtection {
        let sustained = sustainedCelsius.isFinite
            ? min(max(sustainedCelsius, chip.sustainedRange.lowerBound), chip.sustainedRange.upperBound) : chip.standard.sustainedCelsius
        let lowestCritical = max(chip.criticalRange.lowerBound, sustained + Self.minimumGap)
        let critical = criticalCelsius.isFinite ? min(max(criticalCelsius, lowestCritical), chip.criticalRange.upperBound)
            : max(chip.standard.criticalCelsius, lowestCritical)
        return OverheatProtection(enabled: enabled, sustainedCelsius: sustained, criticalCelsius: critical)
    }
}

/// What the app asks for. Per fan, or the same for all when linked.
public struct FanRequest: Codable, Hashable, Sendable {
    public var policies: [Int: FanPolicy]
    public var sensor: ControlSensor
    /// Optional, so requests from earlier versions still decode. Missing means `.normal`.
    public var response: FanResponse?
    /// Optional for the same reason. Missing means `OverheatProtection.standard`.
    public var protection: OverheatProtection?

    public init(policies: [Int: FanPolicy], sensor: ControlSensor, response: FanResponse? = nil, protection: OverheatProtection? = nil) {
        self.policies = policies
        self.sensor = sensor
        self.response = response
        self.protection = protection
    }
}

/// A manual pause of charging. It ends at the time or at the level, whichever comes first, and always at the safe floor.
/// While it runs the Mac uses its battery even on the adapter, because that is what the only verified key does.
public struct ChargePause: Codable, Hashable, Sendable {
    /// Wall-clock end, so a pause survives a helper restart.
    public var until: Date?
    /// Ends when the battery is at or below this level.
    public var untilPercent: Int?

    public init(until: Date?, untilPercent: Int?) {
        self.until = until
        self.untilPercent = untilPercent
    }
}

public struct ChargeRequest: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var limit: Int
    /// Charging resumes this many percent below the limit.
    public var sailing: Int
    public var heatProtection: Bool
    public var heatLimit: Double
    public var dischargeToLimit: Bool
    public var topUp: Bool
    /// Overrides the limit while set. Optional, so requests from earlier versions still decode.
    public var pause: ChargePause?

    public init(
        enabled: Bool, limit: Int, sailing: Int, heatProtection: Bool, heatLimit: Double, dischargeToLimit: Bool, topUp: Bool,
        pause: ChargePause? = nil
    ) {
        self.enabled = enabled
        self.limit = limit
        self.sailing = sailing
        self.heatProtection = heatProtection
        self.heatLimit = heatLimit
        self.dischargeToLimit = dischargeToLimit
        self.topUp = topUp
        self.pause = pause
    }

    public static let off = ChargeRequest(enabled: false, limit: 80, sailing: 5, heatProtection: true, heatLimit: 40, dischargeToLimit: false, topUp: false)
}

public enum Capability: Codable, Hashable, Sendable {
    case available
    /// Read-only, with a reason the UI shows as written.
    case unavailable(String)

    public var isAvailable: Bool { self == .available }
}

public enum ChargeAction: String, Codable, Hashable, Sendable {
    case allowCharging
    case inhibitCharging
    case dischargeOnAdapter
}

public struct HelperStatus: Codable, Hashable, Sendable {
    public var protocolVersion: Int
    public var fanCapability: Capability
    public var chargeCapability: Capability
    public var fanRequest: FanRequest?
    public var chargeRequest: ChargeRequest
    public var chargeAction: ChargeAction
    public var fansUnderControl: [Int]
    public var targets: [Int: Double]
    public var supervisorReason: String?
    public var lastError: String?
    /// The fans went back to macOS only because the app was not heard from. The app may then ask again by itself. After any
    /// other hand-back, such as heat or another tool, it must not. Optional, so an older helper's answer still decodes.
    public var appWentSilent: Bool?
    /// Set while a curve is at its bottom and macOS has the fans: the temperature above which the curve takes over.
    public var autoUntil: Double?
    /// A sentence about something that is not an error, such as another program holding a fan. Optional like the others.
    public var notice: String?

    public init(
        protocolVersion: Int, fanCapability: Capability, chargeCapability: Capability, fanRequest: FanRequest?,
        chargeRequest: ChargeRequest, chargeAction: ChargeAction, fansUnderControl: [Int], targets: [Int: Double],
        supervisorReason: String?, lastError: String?, appWentSilent: Bool? = nil, autoUntil: Double? = nil, notice: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.fanCapability = fanCapability
        self.chargeCapability = chargeCapability
        self.fanRequest = fanRequest
        self.chargeRequest = chargeRequest
        self.chargeAction = chargeAction
        self.fansUnderControl = fansUnderControl
        self.targets = targets
        self.supervisorReason = supervisorReason
        self.lastError = lastError
        self.appWentSilent = appWentSilent
        self.autoUntil = autoUntil
        self.notice = notice
    }
}

/// Reply to every call. `error` is a sentence the UI can show as written.
public struct HelperReply: Codable, Sendable {
    public var status: HelperStatus
    public var error: String?

    public init(status: HelperStatus, error: String?) {
        self.status = status
        self.error = error
    }
}

/// The whole privileged surface. There is deliberately no call that takes a key or raw bytes.
/// Payloads are JSON, decoded and validated in the helper.
@objc public protocol HelperXPC {
    func status(reply: @escaping @Sendable (Data?) -> Void)
    func applyFans(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func applyCharge(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func applyEnergy(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func applyChargeLimit(_ request: Data, reply: @escaping @Sendable (Data?) -> Void)
    func heartbeat()
    func restoreDefaults(reply: @escaping @Sendable (Data?) -> Void)
}

/// The app was called jMacosTweaker up to version 0.3.4. Identifiers and folders keep that name, so that settings, history and
/// the helper carry over.
public enum HelperPaths {
    public static let binary = "/Library/PrivilegedHelperTools/com.jmacostweaker.helper"
    public static let launchDaemon = "/Library/LaunchDaemons/com.jmacostweaker.helper.plist"
    public static let supportDirectory = "/Library/Application Support/jMacosTweaker"
    public static let pinFile = supportDirectory + "/pinned-client.json"
    public static let journalFile = supportDirectory + "/restore-journal.json"
    public static let chargeFile = supportDirectory + "/charge-policy.json"
    /// The limit macOS had before one below 80% was set. `uninstall_helper.sh` looks for it too.
    public static let chargeLimitFile = supportDirectory + "/charge-limit.json"
    public static let undoChargeLimitOption = "--undo-charge-limit"
    public static let unverifiedFlagFile = supportDirectory + "/allow-unverified-control"
    public static let installedApp = "/Applications/Gliese.app"
}

/// The root-owned file that allows control on a Mac that is not on the verified list. It names the model and macOS major
/// version it was given for, such as `Mac16,5 27`, so a new macOS version needs a new decision.
public enum UnverifiedFlag {
    public static func allows(contents: Data?, model: String, osMajor: Int) -> Bool {
        guard let contents, let text = String(data: contents, encoding: .utf8) else { return false }
        // Up to version 0.3.1 the file was empty and counted for every Mac and version. That is no decision about this one.
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == "\(model) \(osMajor)"
    }
}

public struct PinnedClient: Codable, Hashable, Sendable {
    public var cdhash: String
    public var path: String

    public init(cdhash: String, path: String) {
        self.cdhash = cdhash
        self.path = path
    }
}

/// The three energy modes in System Settings, under Battery.
public enum EnergyMode: Int, Codable, CaseIterable, Hashable, Sendable {
    case automatic = 0
    case lowPower = 1
    case highPower = 2
}

public enum PowerSource: String, Codable, CaseIterable, Hashable, Sendable {
    case battery
    case adapter
}

/// One energy mode for one power source. The helper passes it on to macOS; it is not control the app has to give back.
public struct EnergyRequest: Codable, Hashable, Sendable {
    public var source: PowerSource
    public var mode: EnergyMode

    public init(source: PowerSource, mode: EnergyMode) {
        self.source = source
        self.mode = mode
    }
}

/// A limit below 80% for macOS's own charge limit. The app sets the others itself, without the helper.
public struct ChargeLimitRequest: Codable, Hashable, Sendable {
    public var limit: Int

    public init(limit: Int) {
        self.limit = limit
    }
}
