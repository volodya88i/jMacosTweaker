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

/// The Finder, as far as restarting it goes. Tests have one of their own.
@MainActor
protocol FinderControlling {
    var isRunning: Bool { get }
    /// Asks it to quit, which it may take its time over.
    func quit()
    func open() async
}

struct SystemFinder: FinderControlling {
    private let identifier = "com.apple.finder"

    private var running: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first { !$0.isTerminated }
    }

    var isRunning: Bool { running != nil }

    func quit() { running?.terminate() }

    func open() async {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }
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
    @ObservationIgnored private let finder: any FinderControlling
    @ObservationIgnored private let finderPatience: Duration
    @ObservationIgnored private var reopening: Task<Void, Never>?
    @ObservationIgnored private var pendingRestarts: Set<TweakEffect> = []
    @ObservationIgnored private var restarting: Task<Void, Never>?

    private static let originalsKey = "tweaks.originals"

    init(
        control: ControlModel, defaults: UserDefaults, store: any PreferenceStoring = SystemPreferences(),
        finder: any FinderControlling = SystemFinder(), finderPatience: Duration = .seconds(5)
    ) {
        self.finder = finder
        self.finderPatience = finderPatience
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
        var records = originals
        guard TweakEngine.record(option, of: tweak, in: store, originals: &records) else {
            notice = String(localized: "“\(tweak.title)” is managed by your organization.")
            return
        }
        save(records)
        let succeeded = TweakEngine.apply(option, of: tweak, in: store, originals: &records)
        finish(tweak, records, succeeded)
        notice = succeeded ? nil : String(localized: "macOS did not accept “\(tweak.title)”.")
    }

    private func finish(_ tweak: Tweak, _ records: [PreferenceKey: TweakOriginal], _ succeeded: Bool) {
        originals = records
        save(records)
        selections[tweak.id] = TweakEngine.selection(of: tweak, in: store)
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

    /// Back to what was recorded. What cannot be undone stays listed, and is named.
    func undoAll() {
        var failed: [String] = []
        for tweak in changed {
            var records = originals
            let succeeded = TweakEngine.undo(tweak, in: store, originals: &records)
            finish(tweak, records, succeeded)
            if !succeeded { failed.append(tweak.title) }
        }
        notice = failed.isEmpty ? nil : String(localized: "Could not undo: \(failed.joined(separator: ", ")). These stay listed.")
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

    /// Asks the Finder to quit instead of killing it, because it may be in the middle of copying files, and opens it
    /// again, also if it was not running. The Finder can write its own preferences as it quits, so changes are put in
    /// place again before it opens.
    private func restartFinder() async {
        let wanted = TweakCatalog.all.filter { $0.effect == .restartsFinder }.flatMap(\.keys).map { ($0, store.value($0)) }
        reopening?.cancel()
        reopening = nil
        finder.quit()
        if await finderQuit(within: finderPatience) {
            await reopenFinder(wanted)
            return
        }
        notice = String(localized: "The Finder is still busy. It opens again once it has quit.")
        reopening = Task {
            guard await finderQuit(within: .seconds(600)) else { return }
            await reopenFinder(wanted)
        }
    }

    private func finderQuit(within patience: Duration) async -> Bool {
        let deadline = ContinuousClock.now + patience
        while finder.isRunning, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return !finder.isRunning && !Task.isCancelled
    }

    private func reopenFinder(_ wanted: [(PreferenceKey, TweakValue?)]) async {
        for (key, value) in wanted where store.value(key) != value { _ = store.set(key, to: value) }
        await finder.open()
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
                switch await AdminShell.run(command, prompt: String(localized: "Gliese wants to run “\(task.title)”.")) {
                case .finished: finished = task
                case .cancelled: break
                case let .failed(message, _): notice = message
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

    /// Copies the command and opens Terminal, where the user pastes it. The page reads the real state again when the user
    /// comes back.
    func copyAndOpenTerminal(_ command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            notice = String(localized: "Terminal could not be opened.")
            return
        }
        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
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
            // A choice that did not arrive changes nothing, a scenario's mode included.
            if energyError == nil { onEnergyChosen() }
            await refreshEnergy()
        }
    }
}
