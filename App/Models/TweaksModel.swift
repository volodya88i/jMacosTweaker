import AppKit
import Core
import LocalAuthentication
import Observation
import Shared

/// One-off jobs that fix common annoyances. Each runs a fixed command.
enum MaintenanceTask: String, CaseIterable, Identifiable {
    case sleepDisplay, restartDock, restartFinder, restartMenuBar, clearQuickLook, flushDNS, rebuildSpotlight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleepDisplay: String(localized: "Turn the display off now")
        case .restartDock: String(localized: "Restart the Dock")
        case .restartFinder: String(localized: "Restart the Finder")
        case .restartMenuBar: String(localized: "Restart the menu bar")
        case .clearQuickLook: String(localized: "Clear Quick Look previews")
        case .flushDNS: String(localized: "Flush the DNS cache")
        case .rebuildSpotlight: String(localized: "Rebuild the Spotlight index")
        }
    }

    var detail: String {
        switch self {
        case .sleepDisplay: String(localized: "The Mac keeps working. Any key or a move of the mouse brings the picture back.")
        case .restartDock: String(localized: "When Mission Control, Spaces or the Dock itself get stuck.")
        case .restartFinder: String(localized: "When the desktop or folders stop updating.")
        case .restartMenuBar: String(localized: "When icons disappear or the clock freezes.")
        case .clearQuickLook: String(localized: "When previews and thumbnails show an old version of a file.")
        case .flushDNS: String(localized: "When a site moved and only this Mac cannot reach it.")
        case .rebuildSpotlight: String(localized: "When search misses files that exist. Search is incomplete and the Mac runs warmer until it is done, up to a few hours.")
        }
    }

    var symbol: String {
        switch self {
        case .sleepDisplay: "display"
        case .restartDock: "dock.rectangle"
        case .restartFinder: "folder"
        case .restartMenuBar: "menubar.rectangle"
        case .clearQuickLook: "eye"
        case .flushDNS: "network"
        case .rebuildSpotlight: "magnifyingglass"
        }
    }

    /// Nil for the Finder, which is asked to quit rather than killed.
    var command: [String]? {
        switch self {
        case .sleepDisplay: ["/usr/bin/pmset", "displaysleepnow"]
        case .restartDock: ["/usr/bin/killall", "Dock"]
        case .restartFinder: nil
        case .restartMenuBar: ["/usr/bin/killall", "ControlCenter", "SystemUIServer"]
        case .clearQuickLook: ["/usr/bin/qlmanage", "-r", "cache"]
        case .flushDNS: ["/bin/sh", "-c", "/usr/bin/dscacheutil -flushcache; /usr/bin/killall -HUP mDNSResponder"]
        case .rebuildSpotlight: ["/usr/bin/mdutil", "-E", "/"]
        }
    }

    var needsPassword: Bool { self == .flushDNS || self == .rebuildSpotlight }
}

/// Reads and changes system preferences for the Tweaks page. Shows what the system says, and remembers only what each
/// preference was before this app first changed it.
@MainActor
@Observable
final class TweaksModel {
    private(set) var selections: [String: TweakSelection] = [:]
    private(set) var originals: [PreferenceKey: TweakOriginal]
    /// Changed since launch and not visible until the user logs out.
    private(set) var waitingForLogOut: Set<String> = []
    private(set) var energy = EnergyControl.State()
    private(set) var energyError: String?
    private(set) var touchIDForSudo = false
    private(set) var running: MaintenanceTask?
    private(set) var finished: MaintenanceTask?
    private(set) var notice: String?
    private(set) var dockGaps = 0

    /// The owner chose an energy mode by hand, and macOS has it.
    @ObservationIgnored var onEnergyChosen: () -> Void = {}

    let keepAwake = KeepAwake()
    let efficiency: EfficiencyModel
    /// Asked for when the page opens, not at launch: it loads a framework nothing else here needs.
    @ObservationIgnored private(set) lazy var hasTouchID: Bool = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        return context.biometryType == .touchID && FileManager.default.fileExists(atPath: "/etc/pam.d/sudo_local.template")
    }()

    @ObservationIgnored private let store: any PreferenceStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let control: ControlModel
    @ObservationIgnored private var pendingRestarts: Set<TweakEffect> = []
    @ObservationIgnored private var restarting: Task<Void, Never>?

    private static let originalsKey = "tweaks.originals"

    init(control: ControlModel, defaults: UserDefaults, store: any PreferenceStoring = SystemPreferences()) {
        self.control = control
        self.defaults = defaults
        self.store = store
        efficiency = EfficiencyModel(defaults: defaults)
        originals = defaults.data(forKey: Self.originalsKey)
            .flatMap { try? JSONDecoder().decode([PreferenceKey: TweakOriginal].self, from: $0) } ?? [:]
    }

    /// Everything is read again each time the page opens, because any of it can be changed elsewhere.
    func refresh() async {
        let store = store
        let found = await Task.detached {
            Dictionary(uniqueKeysWithValues: TweakCatalog.all.map { ($0.id, TweakEngine.selection(of: $0, in: store)) })
        }.value
        if found != selections { selections = found }
        let gaps = DockGaps.count(in: store)
        if gaps != dockGaps { dockGaps = gaps }
        let sudo = SudoTouchID.isEnabled(contents: try? String(contentsOfFile: SudoTouchID.path, encoding: .utf8))
        if sudo != touchIDForSudo { touchIDForSudo = sudo }
        await refreshEnergy()
    }

    // MARK: Preferences

    var changed: [Tweak] { TweakEngine.changed(TweakCatalog.all, originals: originals) }

    func isChangedHere(_ tweak: Tweak) -> Bool { tweak.keys.contains { originals[$0] != nil } }

    func choose(_ option: Int, for tweak: Tweak) {
        // The record is saved before the change, so a crash in between can still be undone.
        var updated = originals
        let trial = TweakEngine.apply(option, of: tweak, in: DryRun(base: store), originals: &updated)
        guard trial else {
            notice = String(localized: "“\(tweak.title)” is managed by your organization.")
            return
        }
        let merged = originals.merging(updated) { current, _ in current }
        save(merged)
        var final = originals
        let succeeded = TweakEngine.apply(option, of: tweak, in: store, originals: &final)
        originals = final
        save(final)
        selections[tweak.id] = TweakEngine.selection(of: tweak, in: store)
        notice = succeeded ? nil : String(localized: "macOS did not accept “\(tweak.title)”.")
        guard succeeded else { return }
        switch tweak.effect {
        case .restartsDock, .restartsFinder: scheduleRestart(tweak.effect)
        case .logOut: waitingForLogOut.insert(tweak.id)
        case .now, .reopenApps: break
        }
    }

    func dismissNotice() { notice = nil }

    // MARK: Dock gaps

    func addDockGap(small: Bool) {
        DockGaps.add(small: small, in: store)
        dockGaps = DockGaps.count(in: store)
        scheduleRestart(.restartsDock)
    }

    func removeDockGaps() {
        DockGaps.removeAll(in: store)
        dockGaps = DockGaps.count(in: store)
        scheduleRestart(.restartsDock)
    }

    func undoAll() {
        for tweak in changed { choose(0, for: tweak) }
    }

    private func save(_ value: [PreferenceKey: TweakOriginal]) {
        if value.isEmpty {
            defaults.removeObject(forKey: Self.originalsKey)
        } else if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: Self.originalsKey)
        }
    }

    // MARK: Restarts

    /// Several switches in a row cause one restart, once the user has stopped clicking.
    private func scheduleRestart(_ effect: TweakEffect) {
        pendingRestarts.insert(effect)
        restarting?.cancel()
        restarting = Task {
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            let effects = pendingRestarts
            pendingRestarts = []
            if effects.contains(.restartsDock) { _ = await Self.run(["/usr/bin/killall", "Dock"]) }
            if effects.contains(.restartsFinder) { await restartFinder() }
        }
    }

    /// Asks the Finder to quit instead of killing it, because it may be in the middle of copying files. The Finder can
    /// write its own preferences as it quits, so changes are put in place again before it opens.
    private func restartFinder() async {
        let identifier = "com.apple.finder"
        let wanted = TweakCatalog.all.filter { $0.effect == .restartsFinder }.flatMap(\.keys).map { ($0, store.value($0)) }
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first else { return }
        finder.terminate()
        for _ in 0..<50 where !finder.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
        guard finder.isTerminated else {
            notice = String(localized: "The Finder is busy, so it was not restarted. The change shows the next time it starts.")
            return
        }
        for (key, value) in wanted where store.value(key) != value { _ = store.set(key, to: value) }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    // MARK: Maintenance

    func run(_ task: MaintenanceTask) {
        guard running == nil else { return }
        running = task
        finished = nil
        notice = nil
        Task {
            defer { running = nil }
            guard let command = task.command else {
                await restartFinder()
                if notice == nil { finished = task }
                return
            }
            if task.needsPassword {
                switch await AdminShell.run(command, prompt: String(localized: "jMacosTweaker wants to run “\(task.title)”.")) {
                case .finished: finished = task
                case .cancelled: break
                case let .failed(message): notice = message
                }
            } else if await Self.run(command) {
                finished = task
            } else {
                notice = String(localized: "“\(task.title)” did not finish.")
            }
        }
    }

    private nonisolated static func run(_ command: [String]) async -> Bool {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: command[0])
            process.arguments = Array(command.dropFirst())
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
    }

    // MARK: Touch ID for sudo

    /// Opens Terminal with the command. The page reads the real state again when the user comes back.
    func setTouchIDForSudo(_ enabled: Bool) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Touch ID for sudo \(UUID().uuidString.prefix(8)).command")
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal"),
              FileManager.default.createFile(atPath: file.path, contents: Data(SudoTouchID.terminalScript(enable: enabled).utf8), attributes: [.posixPermissions: 0o700]) else {
            notice = String(localized: "Terminal could not be opened.")
            return
        }
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Energy mode

    func refreshEnergy() async {
        let state = await Task.detached { EnergyControl.read(run: PowerTool.run) }.value
        if state != energy { energy = state }
    }

    /// Goes through the helper, so switching modes does not ask for a password every time.
    var canSetEnergy: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("--preview-controls") { return true }
        #endif
        return control.helper.state == .running
    }

    func setEnergy(_ mode: EnergyMode, for source: PowerSource) {
        energy.modes[source] = mode
        Task {
            energyError = await control.helper.applyEnergy(EnergyRequest(source: source, mode: mode))
            onEnergyChosen()
            await refreshEnergy()
        }
    }
}

/// Answers from the real store and swallows writes, to learn what a change would record before making it.
private struct DryRun: PreferenceStoring {
    let base: any PreferenceStoring

    func value(_ key: PreferenceKey) -> TweakValue? { base.value(key) }
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool { true }
    func isManaged(_ key: PreferenceKey) -> Bool { base.isManaged(key) }
}
