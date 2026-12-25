import Foundation

/// Charge limits below 80%, which System Settings does not offer.
///
/// macOS accepts only 80 to 100 from its own client, but the service behind it takes any number from its preferences.
/// The helper changes that one number and nothing else: the limit stays macOS's own, so it also holds while the Mac
/// sleeps, after a restart and without this app. Read in the binaries of macOS 27.3; other versions are not offered it.
public enum LowChargeLimit {
    public static let range = 50...79
    /// What the app offers, below the values macOS lists itself.
    public static let options = [50, 55, 60, 65, 70, 75]
    /// The lowest value macOS takes from its own client.
    public static let lowestSupported = 80

    /// Whether there is a battery to limit is known to macOS's client, which is missing or refuses without one.
    public static func isSupported(osMajor: Int) -> Bool { osMajor == 27 }
}

/// What powerd really enforces. The client only repeats the number that was asked for: others saw it answer 62 while
/// powerd held 80. The file is readable without rights.
public enum EnforcedChargeLimit {
    public static let path = "/Library/Preferences/com.apple.powerd.charging.plist"

    /// Every limit in force. Empty on battery, where powerd keeps none, and nil if the file cannot be understood.
    public static func read() -> [Int]? {
        FileManager.default.contents(atPath: path).flatMap(parse)
    }

    public static func parse(_ data: Data) -> [Int]? {
        guard let file = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let archived = file["policies"] as? Data,
              let archive = try? PropertyListSerialization.propertyList(from: archived, format: nil) as? [String: Any],
              let objects = archive["$objects"] as? [Any] else { return nil }
        return objects.compactMap { object in
            guard let policy = object as? [String: Any], let limit = policy["soclimit"] as? Int,
                  policy["terminated"] as? Bool != true else { return nil }
            return limit
        }
    }
}

/// Whether a limit below 80% does its work. Setting it is not enough to know: macOS takes it over on its own time, and only
/// on the adapter.
public enum ChargeLimitStanding: Equatable, Sendable {
    /// Not one of ours, so nothing needs saying.
    case regular
    case inForce
    case takingOver
    case whenPluggedIn
    case unconfirmed

    /// How long macOS may take. Others measured half a minute, and a little more under load.
    public static let patience: TimeInterval = 90

    public static func of(limit: Int?, enforced: [Int]?, onAdapter: Bool, waited: TimeInterval) -> ChargeLimitStanding {
        guard let limit, limit < LowChargeLimit.lowestSupported else { return .regular }
        guard onAdapter else { return .whenPluggedIn }
        if enforced?.contains(limit) == true { return .inForce }
        return waited < patience ? .takingOver : .unconfirmed
    }
}
