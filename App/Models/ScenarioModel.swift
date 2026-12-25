import AppKit
import Core
import IOKit.ps
import Observation
import Shared

/// The open apps. macOS announces no launch for apps without a Dock icon, so the list itself is watched.
@MainActor
protocol RunningApps {
    var bundleIdentifiers: Set<String> { get }
    /// Calls `change` whenever the list changes, until the returned object is released.
    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> AnyObject
}

struct WorkspaceApps: RunningApps {
    var bundleIdentifiers: Set<String> { Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)) }

    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            Task { @MainActor in change() }
        }
    }
}

/// The energy mode belongs to macOS and is changed by the helper, but wanted by the scenarios. `ControlModel` asks for it
/// whenever it compares what is wanted with what is there.
@MainActor
protocol EnergyKeeping: AnyObject {
    /// A scenario's mode has not arrived, or the owner's has not been put back.
    var hasOpenEnergy: Bool { get }
    /// Starts what is missing. One that failed before waits for `retrying`, so whoever calls it sets the pace.
    func syncEnergy(retrying: Bool)
    /// Waits for what `syncEnergy` started.
    func finishEnergy() async
    /// Puts the owner's mode back before the helper goes. False if it stayed changed.
    func giveBackEnergy() async -> Bool
}

/// Runs the owner's scenarios. Everything it waits for arrives as an event, so it costs nothing while nothing changes,
/// and it listens only for what the scenarios that are on ask about.
@MainActor
@Observable
final class ScenarioModel: EnergyKeeping {
    /// Scenarios whose conditions hold now, in the order of the list.
    private(set) var active: [Scenario] = []
    private(set) var outcome = ScenarioOutcome()
    private(set) var energyError: String?
    /// Separate from the owner's own Keep Awake, so neither ends the other.
    let awake = KeepAwake()

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let control: ControlModel
    @ObservationIgnored private let tweaks: TweaksModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let readEnergy: @Sendable () -> EnergyControl.State
    @ObservationIgnored private var takenOver: [ScenarioSetting: UUID] = [:]
    @ObservationIgnored private var known: [Scenario] = []
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private let apps: any RunningApps
    @ObservationIgnored private var appList: AnyObject?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var pending: (target: [UUID], task: Task<Void, Never>)?
    @ObservationIgnored private var energyTask: Task<Void, Never>?
    @ObservationIgnored private var energyChanged = false
    @ObservationIgnored private(set) var hasOpenEnergy = false
    @ObservationIgnored private var energyFailed = false

    private static let recordKey = "scenarios.energyBefore"

    init(settings: AppSettings, control: ControlModel, tweaks: TweaksModel, defaults: UserDefaults, apps: any RunningApps = WorkspaceApps(),
         readEnergy: @escaping @Sendable () -> EnergyControl.State = { EnergyControl.read(run: PowerTool.run) }) {
        self.apps = apps
        self.settings = settings
        self.control = control
        self.tweaks = tweaks
        self.defaults = defaults
        self.readEnergy = readEnergy
    }

    func start() {
        control.onFansChosen = { [weak self] in self?.takeOver(.fans) }
        control.energy = self
        tweaks.onEnergyChosen = { [weak self] in self?.takeOver(.energy) }
        known = settings.stored.scenarios
        // One from before a crash still has to be put back.
        hasOpenEnergy = record != nil
        listen()
        apply(matching())
    }

    /// Runs after every settings change, so it does nothing unless scenarios changed.
    func settingsChanged() {
        let scenarios = settings.stored.scenarios
        guard scenarios != known else { return }
        known = scenarios
        listen()
        apply(matching())
    }

    // MARK: Conditions

    private func matching() -> [Scenario] {
        return ScenarioRules.active(known, in: ScenarioState(
            openApps: apps.bundleIdentifiers,
            frontApp: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            power: Self.powerSource(),
            hasExternalDisplay: Self.hasExternalDisplay()
        ))
    }

    private static func powerSource() -> PowerSource {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        return IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSBatteryPowerValue ? .battery : .adapter
    }

    private static func hasExternalDisplay() -> Bool {
        // Online displays, not `NSScreen.screens`, which leaves out a display that mirrors another.
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(displays.count), &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private func listen() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        appList = nil
        let conditions = known.filter { $0.isOn && $0.isComplete }.map(\.when)
        guard !conditions.isEmpty else {
            scheduleClock()
            return
        }
        func on(_ name: Notification.Name, _ center: NotificationCenter) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.conditionsMayHaveChanged() }
            }))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        if conditions.contains(where: { !$0.apps.isEmpty }) {
            appList = apps.observe { [weak self] in self?.conditionsMayHaveChanged() }
        }
        if conditions.contains(where: { !$0.apps.isEmpty && $0.inFront }) { on(NSWorkspace.didActivateApplicationNotification, workspace) }
        if conditions.contains(where: { $0.externalDisplay != nil }) { on(NSApplication.didChangeScreenParametersNotification, .default) }
        if conditions.contains(where: { $0.hours != nil }) {
            on(.NSSystemClockDidChange, .default)
            on(.NSSystemTimeZoneDidChange, .default)
        }
        on(NSWorkspace.didWakeNotification, workspace)
        scheduleClock()
    }

    /// Sleeps until an hour in some scenario begins or ends.
    private func scheduleClock() {
        clock?.cancel()
        let now = Date()
        let next = known.filter { $0.isOn && $0.isComplete }.compactMap { $0.when.hours?.nextChange(after: now, calendar: .current) }.min()
        clock = next.map { next in
            Task { [weak self] in
                // The wall clock, which goes on while the Mac sleeps. A moment late, so the minute has surely begun.
                try? await Task.sleep(for: .seconds(next.timeIntervalSince(now) + 0.5), clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.conditionsMayHaveChanged()
            }
        }
    }

    /// Also called by the app when the power source changes, which it already listens for.
    func conditionsMayHaveChanged() {
        guard !known.isEmpty else { return }
        scheduleClock()
        let target = matching().map(\.id)
        let current = active.map(\.id)
        if target == current {
            pending?.task.cancel()
            pending = nil
            return
        }
        // The same change again must not start the wait over, or switching apps all the time would put it off forever.
        guard pending?.target != target else { return }
        pending?.task.cancel()
        let delay = ScenarioRules.delay(from: current, to: target)
        pending = (target, Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            pending = nil
            apply(matching())
        })
    }

    // MARK: Effects

    private func apply(_ scenarios: [Scenario]) {
        pending?.task.cancel()
        pending = nil
        if active != scenarios { active = scenarios }
        let ids = Set(scenarios.map(\.id))
        takenOver = takenOver.filter { ids.contains($0.value) }
        updateOutcome()
    }

    private func updateOutcome() {
        let new = ScenarioOutcome(active: active, takenOver: takenOver)
        guard new != outcome else { return }
        let old = outcome
        outcome = new
        if new.fan?.value != old.fan?.value { control.setScenarioFan(new.fan?.value) }
        if new.awake?.value != old.awake?.value {
            awake.stop()
            if let value = new.awake?.value { awake.start(for: nil, keepsDisplayOn: value == .display) }
        }
        if new.energy?.value != old.energy?.value {
            hasOpenEnergy = true
            energyFailed = false
            control.sync()
        }
    }

    /// The owner set this by hand. That counts until the scenario that had decided it ends.
    func takeOver(_ setting: ScenarioSetting) {
        let decided: UUID? = switch setting {
        case .fans: outcome.fan?.scenario
        case .awake: outcome.awake?.scenario
        case .energy: outcome.energy?.scenario
        }
        guard let decided else { return }
        takenOver[setting] = decided
        updateOutcome()
    }

    /// The scenario that decides this now, for a note beside the setting. Nil while it cannot, such as without the helper.
    func name(for setting: ScenarioSetting) -> String? {
        let id: UUID? = switch setting {
        case .fans: control.followsScenario ? outcome.fan?.scenario : nil
        case .awake: outcome.awake?.scenario
        case .energy: tweaks.canSetEnergy ? outcome.energy?.scenario : nil
        }
        return id.flatMap { id in active.first { $0.id == id }?.name }
    }

    // MARK: Energy mode

    private var record: EnergyRecord? {
        get { defaults.data(forKey: Self.recordKey).flatMap { try? JSONDecoder().decode(EnergyRecord.self, from: $0) } }
        set {
            if let data = newValue.flatMap({ try? JSONEncoder().encode($0) }) {
                defaults.set(data, forKey: Self.recordKey)
            } else {
                defaults.removeObject(forKey: Self.recordKey)
            }
        }
    }

    func syncEnergy(retrying: Bool) {
        guard hasOpenEnergy, retrying || !energyFailed else { return }
        // One change at a time. What is wanted can change while the helper is still at work on the last one.
        energyChanged = true
        guard energyTask == nil else { return }
        energyTask = Task {
            while energyChanged {
                energyChanged = false
                await changeEnergy(to: outcome.energy?.value)
            }
            energyTask = nil
        }
    }

    func finishEnergy() async { await energyTask?.value }

    func giveBackEnergy() async -> Bool {
        await finishEnergy()
        await changeEnergy(to: nil)
        // The scenario still wants it, if the helper stays after all.
        hasOpenEnergy = true
        energyFailed = false
        return record == nil
    }

    private func changeEnergy(to wanted: EnergyMode?) async {
        let before = record
        guard wanted != nil || before != nil else { return finished(wanted, nil) }
        if let before, before.applied == wanted, before.isConfirmed { return finished(wanted, nil) }
        // Tried again once the helper answers.
        guard control.helper.state == .running else { return }
        let state = await Task.detached { [readEnergy] in readEnergy() }.value
        guard state.isSupported else { return finished(wanted, nil) }
        let plan = EnergyPlan(wanted: wanted == .highPower && !state.supportsHighPower ? nil : wanted, record: before, current: state.modes)
        // Written first, so a crash in between can still be undone.
        if let new = plan.record, new != before { record = new }
        var error: String?
        for request in plan.requests {
            if let failure = await control.helper.applyEnergy(request) {
                error = failure
            } else if plan.record != nil {
                record?.confirmed.insert(request.source)
            }
        }
        // A mode that could not be put back is tried again.
        if plan.record == nil, error == nil { record = nil }
        finished(wanted, error)
        if !plan.requests.isEmpty { await tweaks.refreshEnergy() }
    }

    private func finished(_ mode: EnergyMode?, _ error: String?) {
        // Something else can be wanted by now.
        hasOpenEnergy = error != nil || mode != outcome.energy?.value
        energyFailed = error != nil
        if error != energyError { energyError = error }
    }

    /// macOS would keep the scenario's energy mode after this app is gone.
    var mustRestoreEnergy: Bool { record != nil && control.helper.state == .running }

    func restoreEnergy() async {
        outcome.energy = nil
        await finishEnergy()
        await changeEnergy(to: nil)
    }
}
