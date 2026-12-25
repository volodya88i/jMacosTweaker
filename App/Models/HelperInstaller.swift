import AppKit
import Core
import Foundation

/// Runs the bundled install and uninstall scripts with administrator rights, from a button instead of Terminal.
///
/// The password dialog can stay open for minutes, and this bundle may sit in a folder other processes can write to. So
/// nothing is trusted by path once the dialog has been answered: root copies the bundle to a private folder, compares the
/// copy with the code hash of this running process, and only then runs the script inside it. The hash covers the scripts
/// and the helper as well.
@MainActor
@Observable
final class HelperInstaller {
    enum Action: Equatable {
        case install(allowUnverified: Bool)
        /// Forced: also when the helper could not confirm that it handed everything back.
        case uninstall(force: Bool)
    }

    private(set) var running: Action?
    private(set) var failure: String?
    private(set) var lastSuccess: Action?
    /// The helper is still installed, because it could not confirm that fans and charging are back to normal.
    private(set) var restoreUnconfirmed = false

    static let installedApp = "/Applications/Gliese.app"

    /// The exit status of `uninstall_helper.sh` when it stopped because a restore record is left.
    nonisolated static let restoreUnconfirmedStatus = 3

    /// `$1` is the app, `$2` the architecture of the code hash `$3`, `$4` the script in its resources, and the rest are the
    /// script's own arguments. The installer in the disk image uses the same text (see tools/make_dmg.sh).
    nonisolated static let verifiedRunner = """
    set -e
    umask 077
    stage="$(/usr/bin/mktemp -d /private/tmp/jmacostweaker-run.XXXXXX)"
    trap "/bin/rm -rf \\"${stage:?}\\"" EXIT
    cd "$stage"
    /usr/bin/ditto --norsrc "$1" Gliese.app
    if ! /usr/bin/codesign --verify --strict --deep -a "$2" -R="cdhash H\\"$3\\"" Gliese.app 2> /dev/null; then
        echo "error: the app on disk was changed or replaced. Quit and open it again." >&2
        exit 1
    fi
    script="Gliese.app/Contents/Resources/$4"
    shift 4
    /bin/bash -p "$script" "$@"
    """

    #if arch(arm64)
    nonisolated static let architecture = "arm64"
    #else
    nonisolated static let architecture = "x86_64"
    #endif

    /// The same command for the button and for Terminal.
    nonisolated static func command(for action: Action, app: String, hash: String) -> [String] {
        let script: [String] = switch action {
        case let .install(allowUnverified):
            ["install_helper.sh", "Gliese.app", "--expect-cdhash", hash] + (allowUnverified ? ["--allow-unverified-control"] : [])
        case let .uninstall(force):
            ["uninstall_helper.sh"] + (force ? ["--force"] : [])
        }
        return RootShell.bash(verifiedRunner, [app, architecture, hash] + script)
    }

    /// Why this copy of the app must not install anything, or nil. Root checks the same again; this explains it sooner.
    nonisolated static func refusal(bundle: URL, hash: String?) -> String? {
        switch hash.map({ OwnCode.check(bundle: bundle, hash: $0) }) ?? .replaced {
        case .same: nil
        case .replaced: String(localized: "The app on disk was changed or replaced. Quit and open it again.")
        case .damaged: String(localized: "This copy of Gliese has been changed since it was signed, so its installer will not run. Download the app again.")
        }
    }

    /// Returns true when the action finished. Cancelling the password dialog is not a failure and shows nothing.
    @discardableResult
    func run(_ action: Action) async -> Bool {
        guard running == nil else { return false }
        failure = nil
        lastSuccess = nil
        restoreUnconfirmed = false
        if let refusal = Self.refusal(bundle: Bundle.main.bundleURL, hash: OwnCode.hash) {
            failure = refusal
            return false
        }
        guard let hash = OwnCode.hash else { return false }
        let prompt = switch action {
        case .install: String(localized: "Gliese wants to install its helper, which controls fans and charging.")
        case .uninstall: String(localized: "Gliese wants to remove its helper. Fans and charging return to macOS.")
        }
        running = action
        defer { running = nil }
        switch await AdminShell.run(Self.command(for: action, app: Bundle.main.bundlePath, hash: hash), prompt: prompt) {
        case .finished:
            lastSuccess = action
            return true
        case .cancelled:
            return false
        case .failed(_, status: Self.restoreUnconfirmedStatus) where action == .uninstall(force: false):
            restoreUnconfirmed = true
            return false
        case let .failed(message, _):
            failure = message
            return false
        }
    }

    /// After installing from somewhere else, such as the disk image, the pinned copy is the one in Applications.
    var shouldRelaunchInstalledCopy: Bool {
        Bundle.main.bundlePath != Self.installedApp && FileManager.default.fileExists(atPath: Self.installedApp)
    }

    /// Waits until this copy has quit, which can take a few seconds. A second copy quits at once, so opening any earlier
    /// would leave none.
    nonisolated static func relaunchScript(after pid: pid_t, opening path: String, with open: String = "/usr/bin/open") -> String {
        "while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done; \(open) \(RootShell.quoted(path))"
    }

    func relaunchInstalledCopy() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.relaunchScript(after: ProcessInfo.processInfo.processIdentifier, opening: Self.installedApp)]
        try? process.run()
        NSApp.quitFromTask()
    }
}
