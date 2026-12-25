import Core
import Foundation
import HelperCore
import notify
import Shared

/// Must run as root, whose preferences macOS's charging service reads.
struct SystemChargeLimit: ChargeLimitPort {
    private static var domain: CFString { "com.apple.smartcharging.topoffprotection" as CFString }
    private static var limitKey: CFString { "mclLimitValue" as CFString }

    private let client: NativeChargeLimitClient

    /// Loads a private framework, so only when a limit is asked for.
    init?() {
        guard let client = NativeChargeLimitClient() else { return nil }
        self.client = client
    }

    func state() -> Int? { client.state() }
    func setSupported(_ limit: Int) -> Bool { client.availableLimits().contains(limit) && client.setLimit(limit) }
    func switchOff() -> Bool { client.switchOff() }

    func stored(_ scope: LimitScope) -> Int? {
        CFPreferencesSynchronize(Self.domain, kCFPreferencesCurrentUser, Self.host(scope))
        return CFPreferencesCopyValue(Self.limitKey, Self.domain, kCFPreferencesCurrentUser, Self.host(scope)) as? Int
    }

    func store(_ limit: Int, _ scope: LimitScope) -> Bool {
        CFPreferencesSetValue(Self.limitKey, limit as CFNumber, Self.domain, kCFPreferencesCurrentUser, Self.host(scope))
        return CFPreferencesSynchronize(Self.domain, kCFPreferencesCurrentUser, Self.host(scope))
    }

    func announce() -> Bool { notify_post("com.apple.smartcharging.defaultschanged") == UInt32(NOTIFY_STATUS_OK) }

    private static func host(_ scope: LimitScope) -> CFString {
        scope == .anyHost ? kCFPreferencesAnyHost : kCFPreferencesCurrentHost
    }

    // MARK: What the helper does with it

    static func apply(_ limit: Int) -> String? {
        guard LowChargeLimit.isSupported(osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
              let control = control() else { return "Limits below 80% are not available on this Mac." }
        if let tool = ConflictDetector.blocker(in: ConflictDetector.detect(), area: .charging) {
            return "The background helper of \(tool.name) is running. Stop it before using the charge limit."
        }
        return control.apply(limit)
    }

    /// Before the helper is removed. True if nothing of ours is left.
    static func undo() -> Bool {
        guard FileManager.default.fileExists(atPath: HelperPaths.chargeLimitFile) else { return true }
        guard let error = control().map({ $0.undo() }) ?? "macOS did not answer about its charge limit." else { return true }
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        return false
    }

    private static func control() -> LowChargeLimitControl? {
        SystemChargeLimit().map { LowChargeLimitControl(port: $0, store: FileStore(path: HelperPaths.chargeLimitFile)) }
    }
}
