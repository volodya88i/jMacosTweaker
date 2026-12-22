import AppKit
import CryptoKit
import Foundation
import Security

/// Runs the bundled install and uninstall scripts with administrator rights, from a button instead of Terminal.
///
/// The password dialog can stay open for minutes, and this bundle may sit in a folder other processes can write to. So
/// nothing is trusted by path once the dialog has been answered: root copies the script to a private folder and runs the
/// copy only if its SHA-256 is the one read here, after this bundle's signature was checked. The script in turn installs
/// only an app with the code hash of this running process.
@MainActor
@Observable
final class HelperInstaller {
    enum Action: Equatable {
        case install(allowUnverified: Bool)
        case uninstall
    }

    private(set) var running: Action?
    private(set) var failure: String?
    private(set) var lastSuccess: Action?

    static let installedApp = "/Applications/jMacosTweaker.app"

    /// `$1` is the script, `$2` its expected SHA-256, and the rest are the script's own arguments.
    static let verifiedRunner = """
    set -e
    umask 077
    stage="$(/usr/bin/mktemp -d /private/tmp/jmacostweaker-run.XXXXXX)"
    trap '/bin/rm -rf "$stage"' EXIT
    /bin/cp "$1" "$stage/script.sh"
    actual="$(/usr/bin/shasum -a 256 "$stage/script.sh" | /usr/bin/cut -c 1-64)"
    if [ "$actual" != "$2" ]; then
        echo "error: the installer changed while macOS waited for the password. Download the app again." >&2
        exit 1
    fi
    shift 2
    /bin/bash "$stage/script.sh" "$@"
    """

    /// Returns true when the action finished. Cancelling the password dialog is not a failure and shows nothing.
    @discardableResult
    func run(_ action: Action) async -> Bool {
        guard running == nil else { return false }
        failure = nil
        lastSuccess = nil
        let name = action == .uninstall ? "uninstall_helper.sh" : "install_helper.sh"
        let script = (Bundle.main.resourcePath ?? "") + "/" + name
        guard let hash = Self.verifiedHash(of: script), let build = HelperClient.ownCodeHash else {
            failure = String(localized: "This copy of jMacosTweaker has been changed since it was signed, so its installer will not run. Download the app again.")
            return false
        }
        var command = ["/bin/bash", "-c", Self.verifiedRunner, "jmacostweaker", script, hash]
        let prompt: String
        switch action {
        case let .install(allowUnverified):
            command += [Bundle.main.bundlePath, "--expect-cdhash", build]
            if allowUnverified { command.append("--allow-unverified-control") }
            prompt = String(localized: "jMacosTweaker wants to install its helper, which controls fans and charging.")
        case .uninstall:
            prompt = String(localized: "jMacosTweaker wants to remove its helper. Fans and charging return to macOS.")
        }
        running = action
        defer { running = nil }
        switch await AdminShell.run(command, prompt: prompt) {
        case .finished:
            lastSuccess = action
            return true
        case .cancelled:
            return false
        case let .failed(message):
            failure = message
            return false
        }
    }

    /// After installing from somewhere else, such as the disk image, the pinned copy is the one in Applications.
    var shouldRelaunchInstalledCopy: Bool {
        Bundle.main.bundlePath != Self.installedApp && FileManager.default.fileExists(atPath: Self.installedApp)
    }

    func relaunchInstalledCopy() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Waits until this copy has quit, so two copies never hold the menu bar at once.
        process.arguments = ["-c", "sleep 1; /usr/bin/open \(AdminShell.shellQuoted(Self.installedApp))"]
        try? process.run()
        NSApp.terminate(nil)
    }

    /// The script's SHA-256, if the whole bundle matches its signature and the script did not change meanwhile.
    private static func verifiedHash(of path: String) -> String? {
        guard let before = FileManager.default.contents(atPath: path), ownSignatureIsValid(),
              let after = FileManager.default.contents(atPath: path), before == after else { return nil }
        return SHA256.hash(data: before).map { String(format: "%02x", $0) }.joined()
    }

    private static func ownSignatureIsValid() -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: SecCSFlags.RawValue(kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode))
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }
}
