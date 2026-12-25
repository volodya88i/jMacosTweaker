import Core
import Foundation
import Observation
import Shared

/// Turns user choices into helper requests, and explains why a control is unavailable.
@MainActor
@Observable
final class ControlModel {
    let helper: HelperClient
    private(set) var conflicts: [ToolConflict] = []
    /// The limit macOS is enforcing, the same setting as System Settings. It holds charge and runs from the adapter.
    private(set) var nativeChargeLimit: Int?
    private(set) var nativeChargeOptions: [Int] = []
    private(set) var nativeChargeError: String?
    private(set) var nativeChargeChecked = false
    /// Whether a limit below 80% has arrived where it counts.
    private(set) var limitStanding = ChargeLimitStanding.regular

    /// The helper has not answered yet, but it is too early to call it broken: a busy Mac can take a minute to start it.
    private(set) var isWaitingForHelper = false

    /// What a scenario wants from the fans, in place of the owner's own setting, which stays as it is.
    private(set) var scenarioFan: ScenarioFan?
    /// The owner chose something for the fans by hand.
    @ObservationIgnored var onFansChosen: () -> Void = {}
    /// The scenarios, which decide the energy mode.
    @ObservationIgnored weak var energy: (any EnergyKeeping)?
    /// The helper was removed, and an energy mode that a scenario had set is still there.
    private(set) var energyStayedChanged = false

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let store: MonitorStore
    @ObservationIgnored private let detectConflicts: @Sendable () -> [ToolConflict]
    @ObservationIgnored private var lastAutoSwitch: Bool?
    @ObservationIgnored private var fanGate = RequestGate<FanRequest>()
    @ObservationIgnored private var chargeGate = RequestGate<ChargeRequest>()
    /// A pause the owner just started or ended, until the helper has answered. From then on it lives in the helper only.
    @ObservationIgnored private var pauseChoice: PauseChoice?
    @ObservationIgnored private var syncing: Task<Void, Never>?
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var pendingSync: Task<Void, Never>?
    @ObservationIgnored private var isRemovingHelper = false
    @ObservationIgnored private var startWatch: Task<Void, Never>?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var recentReconnects: [Date] = []
    /// A limit below 80% that macOS may not name yet, and since when it has had time to take one over.
    @ObservationIgnored private var askedLowLimit: Int?
    @ObservationIgnored private var limitClock = Date()
    @ObservationIgnored private var limitWatch: Task<Void, Never>?
    @ObservationIgnored private var settingLimit: Task<Void, Never>?
    /// Created only on Macs with a battery.
    @ObservationIgnored private lazy var nativeChargeClient: NativeChargeLimitClient? =
        store.availability.hasBattery ? NativeChargeLimitClient() : nil

    init(settings: AppSettings, store: MonitorStore, helper: HelperClient = HelperClient(),
         detectConflicts: @escaping @Sendable () -> [ToolConflict] = { ConflictDetector.detect() }) {
        self.settings = settings
        self.store = store
        self.helper = helper
        self.detectConflicts = detectConflicts
    }

    func start() {
        helper.onInterruption = { [weak self] in self?.helperRestarted() }
        watchControl()
        connect()
        settingsChanged()
    }

    /// Seconds between tries. After a restart of the Mac the helper can need a minute or two before it answers, and one
    /// try at launch left the saved fan mode shown as selected while macOS kept control.
    private static let connectDelays: [Double] = [0, 2, 5, 10, 15, 30, 30, 60, 60, 60]
    /// After those, as long as something is still wanted.
    private static let slowDelay = 300.0

    /// Tries before reinstalling is suggested, about a minute. The rest go on behind that suggestion.
    private static let patientTries = 6

    /// For a helper that starts with nothing: at launch, after a restart and after an install. Fans never stay manual
    /// across a restart of the app or the helper by themselves, so what is wanted has to be sent again.
    private func connect() {
        fanGate.forget()
        chargeGate.forget()
        pursue()
    }

    /// Finds the helper, waiting for it if it is only slow, and stays at it with growing pauses until everything that is
    /// wanted has been answered, or something stands in the way that does not pass by itself.
    private func pursue() {
        connecting?.cancel()
        connecting = Task {
            var tries = 0
            while true {
                let patient = tries < Self.patientTries
                if isWaitingForHelper != patient { isWaitingForHelper = patient }
                let delay = tries < Self.connectDelays.count ? Self.connectDelays[tries] : Self.slowDelay
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                await refresh()
                guard !Task.isCancelled else { return }
                if helper.state == .running {
                    fanGate.retry()
                    chargeGate.retry()
                    energy?.syncEnergy(retrying: true)
                    sync()
                    await syncing?.value
                    await energy?.finishEnergy()
                    guard !Task.isCancelled else { return }
                }
                tries += 1
                // At first the state itself is what is looked for, whether or not anything is wanted.
                let isSearching = Self.isSilent(helper.state) && tries < Self.connectDelays.count
                guard isSearching || hasOpenRequest else { break }
            }
            if isWaitingForHelper { isWaitingForHelper = false }
            connecting = nil
        }
    }

    /// The helper crashed, was replaced, or lost touch with this app. One that keeps doing so is left alone, with fans under
    /// macOS control.
    func helperRestarted(at now: Date = Date()) {
        // One loss can be reported in two ways.
        if let last = recentReconnects.last, now.timeIntervalSince(last) < 2 { return }
        recentReconnects = recentReconnects.filter { now.timeIntervalSince($0) < 600 } + [now]
        guard recentReconnects.count <= 3 else {
            connecting?.cancel()
            connecting = nil
            isWaitingForHelper = false
            fanGate.giveUp(on: buildFanRequest())
            chargeGate.giveUp(on: buildChargeRequest())
            Task { await helper.refresh() }
            return
        }
        connect()
    }

    /// Someone came back to the app, perhaps after installing the helper in Terminal or stopping another tool.
    func appBecameActive() {
        guard helper.state != .running || hasOpenRequest else { return }
        Task { await refresh() }
    }

    private func refreshConflicts() async {
        let found = await Task.detached { [detectConflicts] in detectConflicts() }.value
        if found != conflicts { conflicts = found }
    }

    func refresh() async {
        await refreshConflicts()
        await refreshNativeCharge()
        await helper.refresh()
    }

    func settingsChanged() {
        syncSoon()
        let enabled = settings.stored.fan.switchByPowerSource
        guard enabled != lastAutoSwitch else { return }
        lastAutoSwitch = enabled
        let demand = enabled ? [SampleDemand(sources: [.battery], interval: 30)] : []
        let engine = store.engine
        Task { await engine.setDemands(owner: "fanAutoSwitch", demand) }
    }

    // MARK: Wanted and held

    private enum Access {
        /// Requests can go out, or can once the helper answers again.
        case usable, silent
        /// Another tool has it, until it quits.
        case inUse
        /// The helper has to be installed first, or this Mac does not allow it.
        case blocked
    }

    private func access(_ area: ControlArea) -> Access {
        switch helper.state {
        case .notInstalled, .needsRepin, .notInstalledCopy, .outdated: return .blocked
        case .running, .checking, .notResponding: break
        }
        if ConflictDetector.blocker(in: conflicts, area: area) != nil { return .inUse }
        guard helper.state == .running, let status = helper.status else { return .silent }
        return (area == .fans ? status.fanCapability : status.chargeCapability).isAvailable ? .usable : .blocked
    }

    private static func isSilent(_ state: HelperState) -> Bool { state == .checking || state == .notResponding }

    /// Whoever finds out that control has become usable, a page, a heartbeat or a retry, does so by changing one of these.
    private func watchControl() {
        withObservationTracking {
            _ = (helper.state, helper.status, conflicts)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.watchControl()
                self?.sync()
            }
        }
    }

    /// Compares what is wanted with what the helper holds and sends the difference: fans, charging and energy mode. Safe to
    /// call at any time, because `RequestGate` holds back what was already answered.
    func sync() {
        syncAgain = true
        guard syncing == nil, !isRemovingHelper else { return }
        syncing = Task {
            while syncAgain, !isRemovingHelper {
                syncAgain = false
                energy?.syncEnergy(retrying: false)
                await syncFans()
                await syncCharge()
            }
            syncing = nil
            if hasOpenRequest, connecting == nil { pursue() }
        }
    }

    /// Sliders and steppers change a setting many times, and only where they stop matters.
    private func syncSoon() {
        pendingSync?.cancel()
        pendingSync = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            sync()
        }
    }

    private func syncFans() async {
        let access = access(.fans)
        if access == .inUse || access == .blocked { fanGate.forget() }
        guard access == .usable else { return }
        let request = buildFanRequest()
        guard fanGate.take(request, isHeld: holdsFans(request)) else { return }
        fanGate.finish(request, answered: await helper.applyFans(request))
        await lookForToolAfterRefusal()
        watchFanStart()
    }

    private func syncCharge() async {
        let access = access(.charging)
        if access == .inUse || access == .blocked { chargeGate.forget() }
        guard access == .usable else { return }
        // The helper ends a top-up by itself.
        if !chargeGate.isAsked, settings.stored.charge.topUp, helper.status?.chargeRequest.topUp == false {
            settings.stored.charge.topUp = false
        }
        let request = buildChargeRequest()
        guard chargeGate.take(request, isHeld: holdsCharge(request)) else { return }
        let choice = pauseChoice
        let answered = await helper.applyCharge(request)
        chargeGate.finish(request, answered: answered)
        if answered, pauseChoice == choice { pauseChoice = nil }
        await lookForToolAfterRefusal()
    }

    /// The helper looks for other tools with every request, so it can know of one before this app does.
    private func lookForToolAfterRefusal() async {
        if helper.state == .running, helper.lastError != nil { await refreshConflicts() }
    }

    /// The helper needs no request for this. Not so if it only holds the same one from before this app was started: sending
    /// it again is what starts the heartbeat, and without that the helper would hand the fans back 20 s later.
    private func holdsFans(_ request: FanRequest) -> Bool {
        func controls(_ request: FanRequest?) -> Bool { request?.policies.values.contains { $0 != .system } ?? false }
        return !controls(request) && !controls(helper.status?.fanRequest)
    }

    private func holdsCharge(_ request: ChargeRequest) -> Bool {
        guard pauseChoice == nil else { return false }
        guard var held = helper.status?.chargeRequest else { return !request.enabled }
        guard request.enabled || held.enabled else { return true }
        held.pause = request.pause
        held.topUp = request.topUp
        return held == request
    }

    /// Something is wanted that has not been answered, and what stands in the way can pass by itself.
    private var hasOpenRequest: Bool {
        if access(.fans) != .blocked {
            let request = buildFanRequest()
            if fanGate.isOpen(request, isHeld: holdsFans(request)) { return true }
        }
        if access(.charging) != .blocked {
            let request = buildChargeRequest()
            if chargeGate.isOpen(request, isHeld: holdsCharge(request)) { return true }
        }
        return (helper.state == .running || Self.isSilent(helper.state)) && energy?.hasOpenEnergy == true
    }

    // MARK: Reasons

    /// What to know about another program that could get in the way, without blocking anything.
    func notices(for area: ControlArea) -> [String] {
        let held = area == .fans ? helper.status?.notice : nil
        return conflicts.filter { $0.tool.controls.contains(area) }.compactMap(\.notice) + [held].compactMap { $0 }
    }

    /// Why fan control is read-only right now, or nil if it is usable.
    var fanBlockReason: String? {
        #if DEBUG
        // `--preview-controls` renders fan controls without a helper, for snapshots. Nothing can be sent without one.
        if CommandLine.arguments.contains("--preview-controls") { return nil }
        #endif
        if let tool = ConflictDetector.blocker(in: conflicts, area: .fans) {
            return String(localized: "The background helper of \(tool.name) is running and can write the same fan settings, even with its app closed. Stop it to use fan control here: sudo launchctl bootout system/\(tool.label)")
        }
        return helperReason ?? capabilityReason(helper.status?.fanCapability)
    }

    var chargeBlockReason: String? {
        #if DEBUG
        if CommandLine.arguments.contains("--preview-controls") { return nil }
        #endif
        if let tool = ConflictDetector.blocker(in: conflicts, area: .charging) {
            return String(localized: "The background helper of \(tool.name) is running and can change charging, even with its app closed. Stop it to use the charge limit here: sudo launchctl bootout system/\(tool.label)")
        }
        return helperReason ?? capabilityReason(helper.status?.chargeCapability)
    }

    private func capabilityReason(_ capability: Capability?) -> String? {
        if case let .unavailable(reason) = capability { return reason }
        return nil
    }

    private var helperReason: String? {
        switch helper.state {
        case .checking: String(localized: "Checking the helper.")
        case .notInstalled: String(localized: "Control needs the privileged helper. Monitoring works without it.")
        case .needsRepin: String(localized: "This build is new, so the helper refuses it until you update the helper.")
        case .notInstalledCopy: String(localized: "The helper trusts the copy in Applications, not this one. Open that copy, or update the helper from this one.")
        case .outdated: String(localized: "The helper is from an earlier version. Update it to use control.")
        case .notResponding where isWaitingForHelper: String(localized: "The helper is starting. On a busy Mac this can take a minute.")
        case .notResponding: String(localized: "The helper is not responding. Installing it again usually fixes this.")
        case .running: nil
        }
    }

    /// Installed tools that are idle right now. Shown as a note only.
    var idleConflictNames: [String] {
        conflicts.filter { !$0.isRunning }.map(\.tool.name)
    }

    let installer = HelperInstaller()
    /// Replaced in tests, where no password dialog may appear.
    @ObservationIgnored lazy var uninstall: (_ force: Bool) async -> Bool = { [installer] in await installer.run(.uninstall(force: $0)) }

    /// Installs or updates the helper from a button. macOS asks for the password; this app never sees it.
    func installHelper(allowUnverified: Bool = false) {
        Task {
            guard await installer.run(.install(allowUnverified: allowUnverified)) else { return }
            if installer.shouldRelaunchInstalledCopy {
                installer.relaunchInstalledCopy()
                return
            }
            // A new helper starts with nothing under control, so the saved fan mode is asked for again.
            recentReconnects = []
            connect()
        }
    }

    /// The helper hands fans and charging back as it exits. The saved choices change only once it is really gone, so
    /// cancelling the password dialog changes nothing. Without `force` it stays if it could not hand everything back.
    func removeHelper(force: Bool = false) {
        guard !isRemovingHelper else { return }
        isRemovingHelper = true
        Task {
            // Only the helper can put back an energy mode that a scenario has set.
            let isEnergyBack = await energy?.giveBackEnergy() ?? true
            let isRemoved = await uninstall(force)
            isRemovingHelper = false
            energyStayedChanged = isRemoved && !isEnergyBack
            guard isRemoved else {
                sync()
                return
            }
            connecting?.cancel()
            connecting = nil
            isWaitingForHelper = false
            settings.stored.fan.preset = .system
            settings.stored.fan.perFan = [:]
            settings.stored.charge = .off
            await helper.refresh()
        }
    }

    /// What the install button runs, for Terminal. Nil if the app was replaced on disk before it could read its own hash.
    /// `allowUnverified` is for a deliberate on-device test on a Mac and macOS version that is not on the verified list.
    func installCommand(allowUnverified: Bool) -> String? {
        OwnCode.hash.map {
            RootShell.forTerminal(HelperInstaller.command(for: .install(allowUnverified: allowUnverified), app: Bundle.main.bundlePath, hash: $0))
        }
    }

    /// Installing now would help. Not while the helper may only be slow.
    var needsHelperInstall: Bool {
        switch helper.state {
        case .running, .checking: false
        case .notResponding: !isWaitingForHelper
        case .notInstalled, .needsRepin, .notInstalledCopy, .outdated: true
        }
    }

    /// A test install is in place, and the next install keeps it.
    var keepsTestInstall: Bool {
        UnverifiedFlag.allows(
            contents: FileManager.default.contents(atPath: HelperPaths.unverifiedFlagFile),
            model: Self.hardwareModel, osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        )
    }

    private static let hardwareModel: String = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var buffer = [UInt8](repeating: 0, count: size)
        guard size > 0, sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }()

    var isUnverifiedOnly: Bool {
        if case let .unavailable(reason) = helper.status?.fanCapability { return reason.contains("not been verified") }
        return false
    }

    // MARK: Fans

    /// The mode the owner gave a fan, or all of them. Nil if each has its own.
    func mode(of fan: Int?) -> FanPreset? {
        let settings = settings.stored.fan
        return fan.map(settings.mode) ?? (settings.linked ? settings.preset : nil)
    }

    /// Whether any fan is set to this mode, so its options matter.
    func uses(_ preset: FanPreset) -> Bool {
        (0..<store.availability.fanCount).contains { settings.stored.fan.mode(of: $0) == preset }
    }

    /// A choice by hand. It wins over a running scenario.
    func select(preset: FanPreset, fan: Int? = nil) {
        onFansChosen()
        fanGate.ask()
        apply(preset: preset, fan: fan)
    }

    /// Without a fan it is for all of them, and links them again.
    private func apply(preset: FanPreset, fan: Int? = nil) {
        if let fan {
            settings.stored.fan.unlink(count: store.availability.fanCount)
            settings.stored.fan.perFan[fan] = preset
        } else {
            settings.stored.fan.setAll(preset)
        }
        sync()
    }

    func setConstant(percent: Double) {
        onFansChosen()
        fanGate.ask()
        settings.stored.fan.constantPercent = min(max(percent, 0), 100)
        syncSoon()
    }

    func setSensor(_ sensor: ControlSensor) {
        onFansChosen()
        fanGate.ask()
        settings.stored.fan.sensor = sensor
        sync()
    }

    func setProtection(_ protection: OverheatProtection) {
        let value = protection.clamped
        guard settings.stored.fan.protection != value else { return }
        settings.stored.fan.protection = value
        syncSoon()
    }

    func setResponse(_ response: FanResponse) {
        guard settings.stored.fan.response != response else { return }
        settings.stored.fan.response = response
        sync()
    }

    func setLinked(_ linked: Bool) {
        onFansChosen()
        fanGate.ask()
        if linked { settings.stored.fan.link() } else { settings.stored.fan.unlink(count: store.availability.fanCount) }
        sync()
    }

    /// Fans that were set separately keep their modes. The curve is the same for all that follow one.
    func setCustomCurve(_ curve: FanCurve) {
        let lifted = CurveMath.liftedToFloor(curve)
        guard case .success = CurveMath.validate(lifted) else { return }
        onFansChosen()
        fanGate.ask()
        settings.stored.fan.customCurve = lifted
        if settings.stored.fan.linked { settings.stored.fan.preset = .custom }
        sync()
    }

    func policy(for preset: FanPreset) -> FanPolicy {
        switch preset {
        case .system: .system
        case .maximum: .maximum
        case .constant: .constant(percent: settings.stored.fan.constantPercent)
        case .custom: .curve(settings.stored.fan.customCurve)
        // Retired; settings are migrated on load, so this is only reached by a stale value.
        case .silent, .balanced, .performance: .curve(settings.stored.fan.customCurve)
        }
    }

    func buildFanRequest() -> FanRequest {
        let fan = settings.stored.fan
        let scenario = scenarioFan.flatMap(resolve)
        var policies: [Int: FanPolicy] = [:]
        for index in 0..<store.availability.fanCount {
            policies[index] = scenario?.policy ?? policy(for: fan.mode(of: index))
        }
        return FanRequest(policies: policies, sensor: scenario?.sensor ?? fan.sensor, response: fan.response, protection: fan.protection)
    }

    /// Nil for a saved curve that is gone. The owner's own setting counts then.
    private func resolve(_ fan: ScenarioFan) -> (policy: FanPolicy, sensor: ControlSensor?)? {
        switch fan {
        case .auto: (.system, nil)
        case .maximum: (.maximum, nil)
        case let .fixed(percent): (.constant(percent: percent), nil)
        case let .curve(name): settings.stored.fan.saved.first { $0.name == name }.map { (.curve($0.curve), $0.sensor) }
        }
    }

    /// The fans are really set by a scenario, not only wanted by one.
    var followsScenario: Bool { fanBlockReason == nil && scenarioFan.flatMap(resolve) != nil }

    func setScenarioFan(_ fan: ScenarioFan?) {
        scenarioFan = fan
        sync()
    }

    /// What sets the fans now: a scenario or the owner. Nil if each fan has its own mode.
    var sharedFanTitle: String? {
        followsScenario ? scenarioFan?.title : mode(of: nil)?.title
    }

    /// The curve is at its bottom, so macOS has the fans up to this temperature.
    var fansAutoUntil: Double? { helper.state == .running ? helper.status?.autoUntil : nil }

    /// True in the seconds between asking for manual control and the hardware accepting it.
    var isStartingFans: Bool {
        guard helper.state == .running, let status = helper.status, status.lastError == nil, status.autoUntil == nil,
              let request = status.fanRequest else { return false }
        return request.policies.values.contains { $0 != .system } && status.fansUnderControl.isEmpty
    }

    private func watchFanStart() {
        startWatch?.cancel()
        guard isStartingFans else { return }
        startWatch = Task {
            for _ in 0..<20 where !Task.isCancelled && isStartingFans {
                try? await Task.sleep(for: .seconds(1))
                await helper.refresh()
            }
        }
    }

    // MARK: Saved curves

    func saveCurve(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let fan = settings.stored.fan
        let preset = NamedPreset(name: trimmed, curve: fan.customCurve, sensor: fan.sensor)
        // Replacing keeps the curve's place in the list.
        if let index = settings.stored.fan.saved.firstIndex(where: { $0.name == trimmed }) {
            settings.stored.fan.saved[index] = preset
        } else {
            settings.stored.fan.saved.append(preset)
        }
    }

    func hasSavedCurve(named name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return settings.stored.fan.saved.contains { $0.name == trimmed }
    }

    /// The saved curve the Custom mode is running now, if it has not been edited since.
    var activeSavedCurve: String? {
        let fan = settings.stored.fan
        return fan.saved.first { $0.curve == fan.customCurve && $0.sensor == fan.sensor }?.name
    }

    func renameCurve(_ old: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old else { return }
        settings.stored.fan.saved.removeAll { $0.name == trimmed }
        guard let index = settings.stored.fan.saved.firstIndex(where: { $0.name == old }) else { return }
        settings.stored.fan.saved[index].name = trimmed
        for index in settings.stored.scenarios.indices where settings.stored.scenarios[index].then.fan == .curve(name: old) {
            settings.stored.scenarios[index].then.fan = .curve(name: trimmed)
        }
    }

    func deleteCurve(_ name: String) {
        settings.stored.fan.saved.removeAll { $0.name == name }
    }

    func applySavedCurve(_ preset: NamedPreset) {
        settings.stored.fan.sensor = preset.sensor
        setCustomCurve(preset.curve)
    }

    /// Everything back to first-run values. The macOS charge limit is the user's own setting and stays.
    func resetAllSettings() {
        restoreDefaults()
        var fresh = AppSettings.Stored()
        fresh.hasCompletedOnboarding = true
        settings.stored = fresh
    }

    /// A new choice for the source in use now applies now, not at the next plug or unplug. Nil is for both sources.
    func powerChoiceChanged(for source: PowerSource? = nil) {
        guard source == nil || source == settings.lastPowerSource else { return }
        settings.lastPowerSource = nil
        powerSourceChanged()
    }

    /// Follows the adapter when the option is on. The source is remembered across launches, so starting the app again does
    /// not replace a mode chosen by hand since the last change.
    func powerSourceChanged() {
        if let limit = nativeChargeLimit, limit < LowChargeLimit.lowestSupported {
            limitClock = Date()
            Task { await refreshNativeCharge() }
        }
        guard settings.stored.fan.switchByPowerSource else {
            if settings.lastPowerSource != nil { settings.lastPowerSource = nil }
            return
        }
        guard let external = store.battery.current?.externalConnected else { return }
        let source: PowerSource = external ? .adapter : .battery
        guard source != settings.lastPowerSource else { return }
        settings.lastPowerSource = source
        apply(preset: external ? settings.stored.fan.presetOnAdapter : settings.stored.fan.presetOnBattery)
    }

    // MARK: Charge

    func updateCharge(_ change: (inout ChargeRequest) -> Void) {
        // Changed on a copy: a closure that reads settings while `stored` is being modified in place is an exclusivity
        // violation, which crashes.
        var charge = settings.stored.charge
        change(&charge)
        chargeGate.ask()
        settings.stored.charge = charge
        syncSoon()
    }

    private func buildChargeRequest() -> ChargeRequest {
        var request = settings.stored.charge
        // Changing the limit must not end a running pause.
        request.pause = pauseChoice.map(\.pause) ?? chargePause
        return ChargeStateMachine.clamped(request)
    }

    // MARK: Pause charging

    private struct PauseChoice: Equatable {
        /// Nil ends the pause.
        var pause: ChargePause?
    }

    /// The pause the helper is running, if any. The helper owns it, so it outlives the app and is not saved in settings.
    var chargePause: ChargePause? { helper.status?.chargeRequest.pause }

    /// Sets the adapter aside until the time or the level, whichever comes first. The helper also ends it at 20%,
    /// before sleep, and after a day at most.
    func pauseCharging(for duration: TimeInterval?, untilPercent: Int?) {
        guard chargeBlockReason == nil, duration != nil || untilPercent != nil else { return }
        pauseChoice = PauseChoice(pause: ChargePause(until: duration.map { Date().addingTimeInterval($0) }, untilPercent: untilPercent))
        chargeGate.ask()
        sync()
    }

    func resumeCharging() {
        pauseChoice = PauseChoice(pause: nil)
        chargeGate.ask()
        sync()
    }

    /// "Until 17:30 or 50%", for status lines.
    static func describe(_ pause: ChargePause) -> String {
        let time = pause.until.map { $0.formatted(date: .omitted, time: .shortened) }
        let level = pause.untilPercent.map { "\($0)%" }
        switch (time, level) {
        case let (time?, level?): return String(localized: "until \(time) or \(level)")
        case let (time?, nil): return String(localized: "until \(time)")
        case let (nil, level?): return String(localized: "until \(level)")
        default: return ""
        }
    }

    // MARK: Native charge limit

    private func refreshNativeCharge() async {
        defer { if !nativeChargeChecked { nativeChargeChecked = true } }
        guard let client = nativeChargeClient else { return }
        let state = await Task.detached { (client.availableLimits(), client.currentLimit(), EnforcedChargeLimit.read()) }.value
        if nativeChargeOptions != state.0 { nativeChargeOptions = state.0 }
        let waited = Date().timeIntervalSince(limitClock)
        // For some seconds macOS can still name the limit from before.
        if let asked = askedLowLimit, state.1 != asked, waited < 30 { return updateStanding(state.2, waited: waited) }
        askedLowLimit = nil
        if nativeChargeLimit != state.1 { nativeChargeLimit = state.1 }
        updateStanding(state.2, waited: waited)
    }

    private func updateStanding(_ enforced: [Int]?, waited: TimeInterval) {
        let standing = ChargeLimitStanding.of(
            limit: nativeChargeLimit, enforced: enforced, onAdapter: store.battery.current?.externalConnected ?? true, waited: waited
        )
        if limitStanding != standing { limitStanding = standing }
        guard standing == .takingOver, limitWatch == nil else { return }
        limitWatch = Task { [weak self] in
            while !Task.isCancelled, self?.limitStanding == .takingOver {
                try? await Task.sleep(for: .seconds(3))
                await self?.refreshNativeCharge()
            }
            self?.limitWatch = nil
        }
    }

    /// Everything the owner can choose here. Values below 80% need the helper.
    var chargeLimitOptions: [Int] {
        guard !nativeChargeOptions.isEmpty else { return [] }
        return (offersLowLimits ? LowChargeLimit.options : []) + nativeChargeOptions
    }

    private var knowsLowLimits: Bool {
        LowChargeLimit.isSupported(osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    private var offersLowLimits: Bool {
        guard knowsLowLimits else { return false }
        #if DEBUG
        if CommandLine.arguments.contains("--preview-controls") { return true }
        #endif
        return helper.state == .running && ConflictDetector.blocker(in: conflicts, area: .charging) == nil
    }

    /// Why nothing below 80% is on offer although this Mac could do it.
    var lowLimitHint: String? {
        guard knowsLowLimits, !offersLowLimits else { return nil }
        if let tool = ConflictDetector.blocker(in: conflicts, area: .charging) {
            return String(localized: "Limits from 50% are not available while the background helper of \(tool.name) is running.")
        }
        return String(localized: "With the helper you can also choose limits from 50%.")
    }

    func setNativeChargeLimit(_ value: Int) {
        guard value != nativeChargeLimit, value < LowChargeLimit.lowestSupported || nativeChargeClient != nil else { return }
        // Shown at once, so that the slider does not jump back. What macOS says then counts.
        nativeChargeLimit = value
        nativeChargeError = nil
        limitClock = Date()
        let isLow = value < LowChargeLimit.lowestSupported
        askedLowLimit = isLow ? value : nil
        let (client, earlier) = (nativeChargeClient, settingLimit)
        // One after the other. Two at once would leave it to chance which limit stays.
        settingLimit = Task {
            await earlier?.value
            if isLow {
                if let failure = await helper.applyChargeLimit(value) {
                    nativeChargeError = failure
                    askedLowLimit = nil
                }
            } else if let client, case .failure = await Task.detached(operation: { NativeChargeLimit.apply(value, using: client) }).value {
                nativeChargeError = String(localized: "macOS did not accept this limit. You can change it in System Settings, under Battery.")
            }
            await refreshNativeCharge()
        }
    }

    // MARK: Restore

    func restoreDefaults() {
        onFansChosen()
        settings.stored.fan.preset = .system
        settings.stored.fan.perFan = [:]
        settings.stored.charge = .off
        pauseChoice = nil
        Task {
            await helper.restoreDefaults()
            guard helper.state != .running else { return }
            // No answer. Fans and limit differ from the settings now and are made up for; a pause has to be ended by name.
            pauseChoice = PauseChoice(pause: nil)
            sync()
        }
    }

    // MARK: Status text

    /// What the app is doing right now, in short phrases. Empty when everything is under system control.
    func statusDetails() -> [String] {
        var parts: [String] = []
        if let reason = helper.status?.supervisorReason {
            parts.append(String(localized: "Thermal protection active: \(reason)"))
        }
        if helper.state == .running, helper.status?.fansUnderControl.isEmpty == false {
            parts.append(sharedFanTitle.map { String(localized: "Fans on \($0)") } ?? String(localized: "Fans set per fan"))
        } else if let limit = fansAutoUntil {
            parts.append(String(localized: "Fans on Auto up to \(Format.temperature(limit, unit: settings.stored.temperatureUnit))"))
        }
        if let pause = chargePause {
            parts.append(String(localized: "Charging paused \(Self.describe(pause))"))
        } else if helper.state == .running, settings.stored.charge.enabled {
            parts.append(String(localized: "Charge limit \(settings.stored.charge.limit)%"))
        } else if let limit = nativeChargeLimit, limit < 100 {
            parts.append(String(localized: "Charge limit \(limit)%"))
        }
        return parts
    }
}

extension ScenarioFan {
    var title: String {
        switch self {
        case .auto: FanPreset.system.title
        case .maximum: FanPreset.maximum.title
        case let .fixed(percent): "\(Int(percent))%"
        case let .curve(name): name
        }
    }
}

extension FanPreset {
    var title: String {
        switch self {
        case .system: String(localized: "Auto")
        case .silent: String(localized: "Silent")
        case .balanced: String(localized: "Balanced")
        case .performance: String(localized: "Performance")
        case .maximum: String(localized: "Max")
        case .constant: String(localized: "Fixed")
        case .custom: String(localized: "Custom")
        }
    }
}
