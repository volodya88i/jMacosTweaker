import Core
import Foundation
import Observation
import Shared

/// Turns user choices into helper requests, and explains why a control is unavailable.
@MainActor
@Observable
final class ControlModel {
    let helper = HelperClient()
    private(set) var conflicts: [ToolConflict] = []
    /// The limit macOS is enforcing, the same setting as System Settings. It holds charge and runs from the adapter.
    private(set) var nativeChargeLimit: Int?
    private(set) var nativeChargeOptions: [Int] = []
    private(set) var nativeChargeError: String?
    private(set) var nativeChargeChecked = false

    /// The helper has not answered yet, but it is too early to call it broken: a busy Mac can take a minute to start it.
    private(set) var isWaitingForHelper = false

    /// What a scenario wants from the fans, in place of the owner's own setting, which stays as it is.
    private(set) var scenarioFan: ScenarioFan?
    /// The owner chose something for the fans by hand.
    @ObservationIgnored var onFansChosen: () -> Void = {}
    @ObservationIgnored var onHelperReady: () -> Void = {}
    @ObservationIgnored private var lastFanRequest: FanRequest?

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let store: MonitorStore
    @ObservationIgnored private var lastExternal: Bool?
    @ObservationIgnored private var lastAutoSwitch: Bool?
    @ObservationIgnored private var pendingSpeed: Task<Void, Never>?
    @ObservationIgnored private var pendingProtection: Task<Void, Never>?
    @ObservationIgnored private var pendingCharge: Task<Void, Never>?
    @ObservationIgnored private var startWatch: Task<Void, Never>?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var recentReconnects: [Date] = []
    /// Created only on Macs with a battery.
    @ObservationIgnored private lazy var nativeChargeClient: NativeChargeLimitClient? =
        store.availability.hasBattery ? NativeChargeLimitClient() : nil

    init(settings: AppSettings, store: MonitorStore) {
        self.settings = settings
        self.store = store
    }

    var settingsSnapshot: FanSettings { settings.stored.fan }

    func start() {
        helper.onInterruption = { [weak self] in self?.helperRestarted() }
        connect()
        settingsChanged()
    }

    /// Seconds between tries. After a restart of the Mac the helper can need a minute or two before it answers, and one
    /// try at launch left the saved fan mode shown as selected while macOS kept control.
    private static let connectDelays: [Double] = [0, 2, 5, 10, 15, 30, 30, 60, 60, 60]

    /// Tries before reinstalling is suggested, about a minute. The rest go on behind that suggestion.
    private static let patientTries = 6

    /// Finds the helper, waiting for it if it is only slow, and asks again for the saved fan mode. Fans never stay manual
    /// across a restart of the app or the helper by themselves.
    private func connect() {
        connecting?.cancel()
        connecting = Task {
            for (index, delay) in Self.connectDelays.enumerated() {
                let patient = index < Self.patientTries
                if isWaitingForHelper != patient { isWaitingForHelper = patient }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                await refresh()
                guard !Task.isCancelled else { return }
                switch helper.state {
                case .running:
                    isWaitingForHelper = false
                    // Also when the helper still holds a request, from an app that quit seconds ago: sending one is what
                    // starts the heartbeat, and without that the helper would hand the fans back 20 s later.
                    if wantsFanControl || holdsFanRequest { await sendFans() }
                    onHelperReady()
                    return
                case .checking, .notResponding:
                    continue
                case .notInstalled, .needsRepin, .notInstalledCopy, .outdated:
                    isWaitingForHelper = false
                    return
                }
            }
        }
    }

    /// The helper crashed, was replaced, or lost touch with this app. One that keeps doing so is left alone, with fans under
    /// macOS control.
    private func helperRestarted() {
        let now = Date()
        // One loss can be reported in two ways.
        if let last = recentReconnects.last, now.timeIntervalSince(last) < 2 { return }
        recentReconnects = recentReconnects.filter { now.timeIntervalSince($0) < 600 } + [now]
        guard recentReconnects.count <= 3 else {
            connecting?.cancel()
            isWaitingForHelper = false
            Task { await helper.refresh() }
            return
        }
        connect()
    }

    /// Any fan set to something other than Auto, linked or not.
    private var wantsFanControl: Bool {
        buildFanRequest().policies.values.contains { $0 != .system }
    }

    private var holdsFanRequest: Bool {
        helper.status?.fanRequest?.policies.values.contains { $0 != .system } ?? false
    }

    func refresh() async {
        let found = await Task.detached { ConflictDetector.detect() }.value
        if found != conflicts { conflicts = found }
        await refreshNativeCharge()
        await helper.refresh()
    }

    func settingsChanged() {
        let enabled = settings.stored.fan.switchByPowerSource
        guard enabled != lastAutoSwitch else { return }
        lastAutoSwitch = enabled
        let demand = enabled ? [SampleDemand(sources: [.battery], interval: 30)] : []
        let engine = store.engine
        Task { await engine.setDemands(owner: "fanAutoSwitch", demand) }
    }

    // MARK: Reasons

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
    /// cancelling the password dialog changes nothing.
    func removeHelper() {
        Task {
            guard await installer.run(.uninstall) else { return }
            connecting?.cancel()
            isWaitingForHelper = false
            settings.stored.fan.preset = .system
            settings.stored.fan.perFan = [:]
            settings.stored.charge = .off
            await helper.refresh()
        }
    }

    var installCommand: String {
        let resources = Bundle.main.resourcePath ?? ""
        return "sudo \"\(resources)/install_helper.sh\" \"\(Bundle.main.bundlePath)\""
    }

    /// For a deliberate on-device test on a Mac and macOS version that is not on the verified list.
    var testInstallCommand: String { installCommand + " --allow-unverified-control" }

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

    /// A choice by hand. It wins over a running scenario.
    func select(preset: FanPreset, fan: Int? = nil) {
        onFansChosen()
        apply(preset: preset, fan: fan)
    }

    private func apply(preset: FanPreset, fan: Int? = nil) {
        if let fan {
            settings.stored.fan.perFan[fan] = preset
            settings.stored.fan.linked = false
        } else {
            settings.stored.fan.preset = preset
        }
        Task { await sendFans() }
    }

    /// The slider fires many times while dragging, and only where it stops matters.
    func setConstant(percent: Double) {
        onFansChosen()
        settings.stored.fan.constantPercent = min(max(percent, 0), 100)
        pendingSpeed?.cancel()
        pendingSpeed = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await sendFans()
        }
    }

    func setSensor(_ sensor: ControlSensor) {
        settings.stored.fan.sensor = sensor
        Task { await sendFans() }
    }

    /// Steppers fire on every click, and only where they stop matters.
    func setProtection(_ protection: OverheatProtection) {
        let value = protection.clamped
        guard settings.stored.fan.protection != value else { return }
        settings.stored.fan.protection = value
        pendingProtection?.cancel()
        pendingProtection = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await sendFans()
        }
    }

    func setResponse(_ response: FanResponse) {
        guard settings.stored.fan.response != response else { return }
        settings.stored.fan.response = response
        Task { await sendFans() }
    }

    func setLinked(_ linked: Bool) {
        onFansChosen()
        settings.stored.fan.linked = linked
        Task { await sendFans() }
    }

    func setCustomCurve(_ curve: FanCurve) {
        let lifted = CurveMath.liftedToFloor(curve)
        guard case .success = CurveMath.validate(lifted) else { return }
        onFansChosen()
        settings.stored.fan.customCurve = lifted
        settings.stored.fan.preset = .custom
        Task { await sendFans() }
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
            policies[index] = scenario?.policy ?? policy(for: fan.linked ? fan.preset : fan.perFan[index] ?? .system)
        }
        return FanRequest(policies: policies, sensor: scenario?.sensor ?? fan.sensor, response: fan.response, protection: fan.protection)
    }

    private func sendFans() async {
        guard fanBlockReason == nil else { return }
        let request = buildFanRequest()
        lastFanRequest = request
        await helper.applyFans(request)
        watchFanStart()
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
        let before = buildFanRequest()
        scenarioFan = fan
        if buildFanRequest() != before { Task { await sendFans() } }
    }

    /// Sends the curve a scenario uses again if it was replaced.
    func refreshScenarioFan() {
        guard case .curve = scenarioFan, let lastFanRequest, lastFanRequest.policies != buildFanRequest().policies else { return }
        Task { await sendFans() }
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

    /// A new choice for the source in use now applies now, not at the next plug or unplug.
    func powerChoiceChanged() {
        lastExternal = nil
        powerSourceChanged()
    }

    /// Follows the adapter when the option is on.
    func powerSourceChanged() {
        guard settings.stored.fan.switchByPowerSource, let external = store.battery.current?.externalConnected else { return }
        guard external != lastExternal else { return }
        lastExternal = external
        apply(preset: external ? settings.stored.fan.presetOnAdapter : settings.stored.fan.presetOnBattery)
    }

    // MARK: Charge

    func updateCharge(_ change: (inout ChargeRequest) -> Void) {
        // Changed on a copy: a closure that reads settings while `stored` is being modified in place is an exclusivity
        // violation, which crashes.
        var charge = settings.stored.charge
        change(&charge)
        settings.stored.charge = charge
        // The slider fires many times while dragging, and only where it stops matters.
        pendingCharge?.cancel()
        pendingCharge = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, chargeBlockReason == nil else { return }
            var request = settings.stored.charge
            // A running pause lives in the helper only. Changing the limit must not end it.
            request.pause = chargePause
            await helper.applyCharge(request)
        }
    }

    // MARK: Pause charging

    /// The pause the helper is running, if any. The helper owns it, so it outlives the app and is not saved in settings.
    var chargePause: ChargePause? { helper.status?.chargeRequest.pause }

    /// Sets the adapter aside until the time or the level, whichever comes first. The helper also ends it at 20%,
    /// before sleep, and after a day at most.
    func pauseCharging(for duration: TimeInterval?, untilPercent: Int?) {
        guard chargeBlockReason == nil, duration != nil || untilPercent != nil else { return }
        var request = settings.stored.charge
        request.pause = ChargePause(until: duration.map { Date().addingTimeInterval($0) }, untilPercent: untilPercent)
        Task { await helper.applyCharge(request) }
    }

    func resumeCharging() {
        var request = settings.stored.charge
        request.pause = nil
        Task { await helper.applyCharge(request) }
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
        let state = await Task.detached { (client.availableLimits(), client.currentLimit()) }.value
        if nativeChargeOptions != state.0 { nativeChargeOptions = state.0 }
        if nativeChargeLimit != state.1 { nativeChargeLimit = state.1 }
    }

    func setNativeChargeLimit(_ value: Int) {
        guard let client = nativeChargeClient else { return }
        Task {
            let result = await Task.detached { NativeChargeLimit.apply(value, using: client) }.value
            if case .failure = result {
                nativeChargeError = String(localized: "macOS did not accept this limit. You can change it in System Settings, under Battery.")
            } else {
                nativeChargeError = nil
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
        Task { await helper.restoreDefaults() }
    }

    // MARK: Status text

    /// What the app is doing right now, in short phrases. Empty when everything is under system control.
    func statusDetails() -> [String] {
        var parts: [String] = []
        if let reason = helper.status?.supervisorReason {
            parts.append(String(localized: "Thermal protection active: \(reason)"))
        }
        let fan = settings.stored.fan
        if helper.state == .running, helper.status?.fansUnderControl.isEmpty == false {
            parts.append((followsScenario ? scenarioFan : nil).map { String(localized: "Fans on \($0.title)") } ?? (fan.linked ? String(localized: "Fans on \(fan.preset.title)") : String(localized: "Fans set per fan")))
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
