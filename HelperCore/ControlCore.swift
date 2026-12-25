import Core
import Foundation
import Shared

public struct FanLimits: Equatable, Sendable {
    public var minimum: Double
    public var maximum: Double

    public init(minimum: Double, maximum: Double) {
        self.minimum = minimum
        self.maximum = maximum
    }
}

/// What the loop needs to read. Mocked in tests.
public protocol ControlInputs: Sendable {
    var fanLimits: [Int: FanLimits] { get }
    /// Temperature readings. Empty means the source failed. `full` includes sensors outside the summary groups.
    func readings(full: Bool) -> [SensorReading]
    func summary(_ readings: [SensorReading]) -> TemperatureSummary
    /// Nil for a sensor that has not reported yet.
    func group(of sensor: SensorID) -> SensorGroup?
    func battery() -> ChargeInputs
}

extension TemperatureSummary {
    /// The hottest CPU core, if the cores that get hottest are covered. While they are powered down, all that is known is
    /// "40 °C or cooler", which counts as 40: no value at all would keep the heat from before.
    var coveredCPU: Double? { coversCPU ? cpuHottest ?? SensorPlausibility.diePlaceholder : nil }
}

/// All control decisions, driven by explicit events and a passed-in clock, so every failure path is testable.
/// Not thread-safe: the daemon calls it from one serial queue.
public final class ControlCore: @unchecked Sendable {
    public struct Timing: Sendable {
        /// After the app that asked for control disconnects, fans return to system control this soon. Invariant 3.
        public var disconnectGrace: TimeInterval = 5
        public var heartbeatTimeout: TimeInterval = 20
        /// A gap between ticks longer than this means the helper itself was held up, not the app.
        public var stallThreshold: TimeInterval = 4
        /// Time the app then gets to be heard, once per silence.
        public var stallGrace: TimeInterval = 10
        /// A curve gives the fans back to macOS this far below the point where it took them, once that has lasted this
        /// long. Taking over spins the fans up from a stop, so going back and forth would be heard.
        public var autoReturnMargin = 5.0
        public var autoReturnHold: TimeInterval = 60
        public var sensorStaleAfter: TimeInterval = 5
        /// Times a fan may differ from what was written within `driftWindow` before control is given up. Counted over a
        /// minute, because a tool that writes every other second never differs twice in a row.
        public var maxReasserts = 5
        public var driftWindow: TimeInterval = 60
        /// Time a write gets to show before it is checked. Targets read back late, and moving a slider ticks many times a second.
        public var readBackSettle: TimeInterval = 0.5
        /// A fan that should turn and reports no speed for this long cannot be controlled safely.
        public var standstillAfter: TimeInterval = 30
        /// After a fault, control is tried again after each of these, then given up.
        public var faultRetries: [TimeInterval] = [60, 300, 900]
        /// Faults further apart than this have nothing to do with each other.
        public var faultMemory: TimeInterval = 3600
        /// Fixed speeds move this fast, and so does the macOS floor.
        public var slewPerSecond = 300.0
        public var inhibitEffectTimeout: TimeInterval = 60
        /// Charging that starts again sooner than this after a write is a late or flickering reading, not a cleared key.
        public var inhibitRewriteAfter: TimeInterval = 10
        /// How long the hardware may refuse manual mode after unlocking. On Mac16,8, `Ftst` reads back late and mode
        /// writes are refused for about 3 to 5 s, until the fans have spun up. Firmware controls the fans meanwhile.
        public var unlockSettle: TimeInterval = 15
        /// Ticks of failed hand-back before fans are sent to maximum, which is loud but cannot overheat anything.
        public var releaseFailuresBeforeMaximum = 10
        /// How long sleep or exit may be held up for a hand-back that is not confirmed yet. Nobody can finish it later.
        public var finalHandBack: TimeInterval = 8
        /// A request this long after the sleep message means the message about waking was lost. The clock stands still during
        /// sleep, and a Mac takes at most 30 s to fall asleep.
        public var missedWakeAfter: TimeInterval = 60
        public init() {}
    }

    private let inputs: any ControlInputs
    private let writer: VerifiedWriter
    private let port: any SMCPort
    private let keys: KeyWhitelist
    private let journalStore: any KeyValueStore
    private let chargeStore: any KeyValueStore
    private let timing: Timing
    private let chip: ChipThermals
    /// Wall clock for charge pauses, which end at a time of day. Injected for tests.
    private let wallClock: @Sendable () -> Date
    /// Waits within a step. Injected for tests.
    private let pause: @Sendable (TimeInterval) -> Void
    /// A running program that controls the same thing.
    private let blockingTool: @Sendable (ControlArea) -> KnownTool?

    public private(set) var fanCapability: Capability
    public private(set) var chargeCapability: Capability

    // Who asked for the fans, and whether that app is still there.
    private var connections: [ClientID: Int] = [:]
    private var fanOwner: ClientID?
    private var lastHeartbeat: TimeInterval?
    private var disconnectedAt: TimeInterval?
    private var lastTick: TimeInterval?
    /// Set once after the helper was held up, and cleared by the next heartbeat, so it can never add up.
    private var graceUntil: TimeInterval?
    private var appWentSilent = false

    // What the fans should do.
    private var fanRequest: FanRequest?
    private var supervisor: ThermalSupervisor
    private var ramps: [Int: FanRamp] = [:]
    private var curveGoals: [Int: Double] = [:]
    /// The control temperature with short spikes removed, for curves.
    private var controlFilter = SpikeFilter(window: FanResponse.normal.spikeWindow)
    /// The last filtered control temperature, which stands in for a missing sample.
    private var lastControl: Double?
    private var lastGoodSensor: TimeInterval?
    private var floorFilter = FloorFilter()
    /// Last time the temperature of the cores that get hottest was known, and whether it has been known at all since control
    /// began. Without it neither the floor nor the supervisor protects anything.
    private var lastCoveredAt: TimeInterval = 0
    private var hasCovered = false
    /// The takeover temperature while every curve is at its bottom and macOS has the fans.
    private var autoUntil: Double?
    /// False right after a request, when a cool Mac goes to macOS control at once.
    private var autoDecided = false
    private var coolSince: TimeInterval?

    // What the hardware does.
    private var journal = RestoreJournal()
    private var manualFans: Set<Int> = []
    private var targets: [Int: Double] = [:]
    private var lastSlew: [Int: TimeInterval] = [:]
    /// Last write to each held fan.
    private var writtenAt: [Int: TimeInterval] = [:]
    private var drifts: [Int: [TimeInterval]] = [:]
    private var standstillSince: [Int: TimeInterval] = [:]
    /// Control runs through the unlock, which takes every fan away from the firmware, not only the ones in manual mode.
    private var usesUnlock = false
    /// The hardware wants the unlock before manual mode. Known after the first try.
    private var needsUnlock = false
    private var unlockRequestedAt: TimeInterval?
    private var lastUnlockAttempt: TimeInterval?
    /// Set while an unlock was written and has not been seen to take effect.
    private var unlockPendingSince: TimeInterval?
    /// The same for manual mode, which some Macs accept at once and show seconds later.
    private var modePendingSince: [Int: TimeInterval] = [:]
    private var releaseFailures = 0

    // Trouble.
    private var fanFaulted = false
    private var faultCount = 0
    private var lastFaultAt: TimeInterval?
    private var retryAt: TimeInterval?
    private var faultMessage: String?
    public private(set) var lastError: String?

    // Charging.
    private var chargeRequest: ChargeRequest
    private var chargeMachine = ChargeStateMachine()
    private var appliedCharge: ChargeAction = .allowCharging
    private var chargeChangedAt: TimeInterval = 0
    private var chargeFaulted = false
    private var failedCharge: ChargeRequest?
    /// The battery was seen not to charge since the last write, so the write worked.
    private var chargeStopSeen = false
    /// When a pause ends by the helper's own clock. The time of day can be set back, and the pause would not end.
    private var pauseDeadline: TimeInterval?

    // Time.
    private var asleep = false
    private var asleepSince: TimeInterval = 0
    private var clockNow: TimeInterval = 0
    /// False until every sensor has been listed once, which can take a minute at boot. Again after sleep.
    public private(set) var hasReadSensors = false
    /// Whether the next tick may take that long.
    public var listsSensorsNext: Bool { fanRequestIsActive && !hasReadSensors }

    public init(
        inputs: any ControlInputs, port: any SMCPort, keys: KeyWhitelist, journalStore: any KeyValueStore, chargeStore: any KeyValueStore,
        fanCapability: Capability, chargeCapability: Capability, chip: ChipThermals = .conservative, timing: Timing = Timing(),
        wallClock: @escaping @Sendable () -> Date = { Date() },
        pause: @escaping @Sendable (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        blockingTool: @escaping @Sendable (ControlArea) -> KnownTool? = { _ in nil }
    ) {
        self.inputs = inputs
        self.port = port
        self.keys = keys
        writer = VerifiedWriter(port: port, keys: keys)
        self.journalStore = journalStore
        self.chargeStore = chargeStore
        self.fanCapability = fanCapability
        self.chargeCapability = chargeCapability
        self.chip = chip
        self.timing = timing
        self.wallClock = wallClock
        self.pause = pause
        self.blockingTool = blockingTool
        supervisor = ThermalSupervisor(limits: .init(chip: chip))
        chargeRequest = chargeCapability.isAvailable ? (chargeStore.load(ChargeRequest.self) ?? .off) : .off
    }

    /// At start, undo anything a previous run left behind, before accepting any request. Invariants 3 and 7.
    public func start(now: TimeInterval) {
        clockNow = now
        if let saved = journalStore.load(RestoreJournal.self), !saved.isEmpty {
            journal = saved
            // The run before may have ended right after a write that has not taken effect yet.
            if journal.originalUnlock != nil { unlockPendingSince = now }
            if !keys.hasUnlock { for fan in journal.originalFanModes.keys { modePendingSince[fan] = now } }
            restoreFromJournal()
        }
        relockIfLeftOpen()
    }

    /// Versions up to 0.3.0 could leave the fans unlocked with nothing on record. If no fan is in manual mode, nobody is
    /// using the unlock, so it is taken off. A tool that does control the fans has one in manual mode and is left alone.
    private func relockIfLeftOpen() {
        guard fanCapability.isAvailable, journal.isEmpty, port.read(KeyWhitelist.unlock) == 1, !inputs.fanLimits.isEmpty,
              inputs.fanLimits.keys.allSatisfy({ mode($0).map { $0 != FanModeValue.manual } ?? false }) else { return }
        journal.originalUnlock = 0
        persistJournal()
        finishFanRelease()
    }

    public var needsTimer: Bool {
        !asleep && (fanRequestIsActive || (chargeRequest.enabled && !chargeFaulted) || chargeRequest.pause != nil
            || appliedCharge != .allowCharging || !journal.isEmpty)
    }

    private var fanRequestIsActive: Bool {
        fanRequest.map(Self.isActive) ?? false
    }

    /// False after a fault, which can also have ended the request.
    private var isControlling: Bool { fanRequestIsActive && !fanFaulted }

    private static func isActive(_ request: FanRequest) -> Bool {
        request.policies.values.contains { $0 != .system }
    }

    private func mode(_ fan: Int) -> Double? {
        keys.modes[fan].flatMap { port.read($0) }
    }

    /// Fans in manual mode that this helper did not put there. Another program holds them.
    private var foreignFans: [Int] {
        inputs.fanLimits.keys.sorted().filter { journal.originalFanModes[$0] == nil && mode($0) == FanModeValue.manual }
    }

    // MARK: Events

    public func clientConnected(_ client: ClientID, now: TimeInterval) {
        connections[client, default: 0] += 1
        guard client == fanOwner else { return }
        disconnectedAt = nil
        lastHeartbeat = now
    }

    /// Control ends when the app that asked for it is gone, whoever else is still connected.
    public func clientDisconnected(_ client: ClientID, now: TimeInterval) {
        let left = connections[client, default: 1] - 1
        connections[client] = left > 0 ? left : nil
        if left <= 0, client == fanOwner { disconnectedAt = now }
    }

    public func heartbeat(from client: ClientID, now: TimeInterval) {
        guard client == fanOwner else { return }
        lastHeartbeat = now
        graceUntil = nil
    }

    public func applyFans(_ request: FanRequest, from client: ClientID, now: TimeInterval) -> Result<Void, RequestError> {
        guard fanCapability.isAvailable else { return .failure(.unavailable) }
        let validated: FanRequest
        switch Self.validate(request, limits: inputs.fanLimits, chip: chip) {
        case let .success(value): validated = value
        case let .failure(error): return .failure(error)
        }
        if Self.isActive(validated) {
            if let tool = blockingTool(.fans) { return .failure(.blocked(tool.name)) }
            if let fan = foreignFans.first { return .failure(.heldByAnotherProgram(fan)) }
        }
        clockNow = now
        if asleep, now - asleepSince > timing.missedWakeAfter { wake(now: now) }
        let running = isControlling ? fanRequest : nil
        fanRequest = validated
        fanOwner = client
        lastHeartbeat = now
        disconnectedAt = nil
        graceUntil = nil
        lastTick = nil
        appWentSilent = false
        lastError = nil
        supervisor.configure(.init(validated.protection, chip: chip))
        if let running {
            resetWhatChanged(from: running, to: validated, now: now)
        } else {
            faultCount = 0
            faultMessage = nil
            beginControl(now: now)
        }
        tick(now: now)
        return .success(())
    }

    public func applyCharge(_ request: ChargeRequest, now: TimeInterval) -> Result<Void, RequestError> {
        guard chargeCapability.isAvailable else { return .failure(.unavailable) }
        if request.enabled || request.pause != nil, let tool = blockingTool(.charging) { return .failure(.blocked(tool.name)) }
        let clamped = ChargeStateMachine.validated(request, now: wallClock())
        // A repeat of a request that already failed must not retry: that was a write loop on real hardware.
        if chargeFaulted, clamped == failedCharge { return .failure(.unavailable) }
        // A pause that is only passed along with another change keeps the end it had.
        if request.pause == nil || request.pause != chargeRequest.pause { pauseDeadline = nil }
        chargeRequest = clamped
        chargeFaulted = false
        clockNow = now
        guard chargeStore.save(chargeRequest) else { return .failure(.storageFailed) }
        tick(now: now)
        return .success(())
    }

    /// Everything back to system control. Also the panic button and the uninstall path.
    public func restoreDefaults() {
        endRequest()
        appWentSilent = false
        chargeRequest = .off
        pauseDeadline = nil
        chargeStore.remove()
        chargeFaulted = false
        lastError = nil
        restoreFromJournal()
        relockIfLeftOpen()
    }

    /// On SIGTERM: hands everything back but keeps the charge policy, so it applies again at next start.
    public func prepareForExit() {
        endRequest()
        restoreFromJournal()
        finishHandBack()
    }

    public func willSleep(now: TimeInterval) {
        clockNow = now
        asleep = true
        asleepSince = now
        // Fans have no live controller during sleep, and the battery must not drain unattended: `CHIE` sets the adapter
        // aside, so charging is allowed again. A pause still running picks up again at the first tick after wake.
        applyChargeAction(.allowCharging)
        releaseAllFans()
        finishHandBack()
    }

    public func didWake(now: TimeInterval) {
        clockNow = now
        if asleep { wake(now: now) }
        tick(now: now)
    }

    /// Nothing seen before sleep says anything about the Mac now, and the clock does not show how long it slept.
    private func wake(now: TimeInterval) {
        asleep = false
        hasReadSensors = false
        lastTick = nil
        graceUntil = nil
        lastHeartbeat = now
        beginControl(now: now)
    }

    public func status(protocolVersion: Int) -> HelperStatus {
        HelperStatus(
            protocolVersion: protocolVersion,
            fanCapability: fanCapability,
            chargeCapability: chargeCapability,
            fanRequest: fanRequest,
            chargeRequest: chargeRequest,
            chargeAction: appliedCharge,
            fansUnderControl: manualFans.sorted(),
            targets: targets,
            supervisorReason: supervisor.reason,
            lastError: lastError,
            appWentSilent: appWentSilent,
            autoUntil: fanRequestIsActive ? autoUntil : nil,
            notice: fanCapability.isAvailable ? foreignFans.first.map { "Another program holds fan \($0 + 1) in manual mode." } : nil
        )
    }

    /// A clean start: a new request while nothing was controlled, a new try after a fault, or a Mac that slept.
    private func beginControl(now: TimeInterval) {
        fanFaulted = false
        retryAt = nil
        supervisor.reset()
        ramps = [:]
        curveGoals = [:]
        controlFilter = SpikeFilter(window: (fanRequest?.response ?? .normal).spikeWindow)
        floorFilter = FloorFilter()
        lastControl = nil
        lastGoodSensor = now
        lastCoveredAt = now
        hasCovered = false
        autoUntil = nil
        autoDecided = false
        coolSince = nil
        drifts = [:]
        standstillSince = [:]
        unlockRequestedAt = nil
    }

    /// A change to a running request keeps everything it does not touch: the averages, the minute below a curve's start and
    /// the speed the fans have. Starting over each time let a spike through and stopped fans at once.
    private func resetWhatChanged(from old: FanRequest, to new: FanRequest, now: TimeInterval) {
        if old.sensor != new.sensor {
            controlFilter.reset()
            lastControl = nil
            lastGoodSensor = now
        }
        if old.response != new.response { controlFilter.window = (new.response ?? .normal).spikeWindow }
        if old.sensor != new.sensor || old.response != new.response { ramps = [:] }
        if old.sensor != new.sensor || old.policies != new.policies {
            autoUntil = nil
            autoDecided = false
            coolSince = nil
        }
        for fan in inputs.fanLimits.keys {
            if case .curve = new.policies[fan] { continue }
            ramps[fan] = nil
            curveGoals[fan] = nil
        }
    }

    /// Ends control without a reason to show. The caller hands the fans back.
    private func endRequest() {
        fanRequest = nil
        fanOwner = nil
        beginControl(now: clockNow)
    }

    private func endControl(_ reason: String) {
        releaseAllFans()
        endRequest()
        lastError = reason
    }

    // MARK: Loop

    /// One evaluation. At most about 1 Hz, and only while `needsTimer` is true.
    public func tick(now: TimeInterval) {
        guard !asleep else { return }
        clockNow = now
        // Heartbeats wait in the same queue as this tick. After a hold-up they may not have been read yet.
        if let lastTick, now - lastTick > timing.stallThreshold, graceUntil == nil { graceUntil = now + timing.stallGrace }
        lastTick = now
        tickFans(now: now)
        tickCharge()
    }

    private func tickFans(now: TimeInterval) {
        guard fanCapability.isAvailable, let request = fanRequest, Self.isActive(request) else {
            // Also what is left from a run when control was allowed.
            releaseAllFans()
            supervisor.reset()
            return
        }
        if let reason = staleControllerReason(now: now) {
            endControl(reason)
            appWentSilent = true
            return
        }
        if fanFaulted {
            releaseAllFans()
            guard let retryAt, now >= retryAt, journal.originalFanModes.isEmpty else { return }
            if let tool = blockingTool(.fans) {
                fault("\(tool.name) is running and controls the fans, so they stay under system control.")
                return
            }
            beginControl(now: now)
        }

        var wantsAllSensors = false
        if case .custom = request.sensor { wantsAllSensors = true }
        let readings = inputs.readings(full: wantsAllSensors)
        let summary = inputs.summary(readings)
        hasReadSensors = true
        supervisor.update(summary: summary, now: now)
        if summary.coversCPU {
            lastCoveredAt = now
            hasCovered = true
        }

        // The last resort, with protection on or off: macOS's own control, never a speed this app picks. With protection
        // capped at the owner's curve, heat that still gets this far needs it in both cases. Only a fan at its maximum is
        // better off here, because macOS would slow it down. The unlock is shared, so then the others join it.
        let emergency = supervisor.backstop != nil
        if let backstop = supervisor.backstop, !inputs.fanLimits.contains(where: { isAtMaximum(fan: $0, limits: $1, request) }) {
            endControl("\(backstop), so fans went back to macOS control.")
            return
        }

        handBackSingleFans(request)
        verifyHeldFans()
        guard isControlling else { return }

        // The supervisor cannot protect anything it cannot see. Only Max is safe without temperatures, because nothing
        // cools more. Invariants 3 and 4.
        if needsTemperatures(request), !summary.coversCPU {
            if now - lastCoveredAt > timing.sensorStaleAfter, !hasCovered || autoUntil == nil {
                endControl(hasCovered
                    ? "The CPU temperature could not be read, so fans went back to system control."
                    : "The temperature of this Mac's fastest CPU cores cannot be read, so fan control stays off.")
                return
            }
            if autoUntil != nil {
                releaseAllFans()
                return
            }
            // Nothing is taken over blind. What is already held stays as it is for these few seconds.
            if !hasCovered { return }
        }

        // The macOS floor follows the hottest CPU or GPU, whatever the curve follows, so no request is weaker than macOS.
        let hottest = summary.coveredCPU.map { max($0, summary.gpu ?? $0) }
        let floor = floorFilter.add(hottest, now: now).map(CurveMath.floorPercent) ?? 0
        // While the supervisor is engaged, a curve gets its boost on top, written at once, up to the curve's own top point:
        // protection never goes above what the owner set (owner's request, 2026-11-26). Invariant 4.
        let boosting = supervisor.isOverriding

        var control: Double?
        if request.policies.values.contains(where: { if case .curve = $0 { true } else { false } }) {
            if let raw = controlValue(request.sensor, readings: readings, summary: summary) {
                lastGoodSensor = now
                lastControl = controlFilter.add(raw, now: now)
            } else if now - (lastGoodSensor ?? now) > timing.sensorStaleAfter {
                endControl("The control sensor stopped reporting, so fans went back to system control.")
                return
            }
            control = lastControl
        }

        if let control { decideAuto(request, control: control, boosting: boosting, now: now) }
        if autoUntil != nil {
            // Every tick until nothing is left to undo, like any other hand-back.
            releaseAllFans()
            ramps = [:]
            curveGoals = [:]
            clearFaultMessage()
            return
        }

        for (fan, limits) in inputs.fanLimits.sorted(by: { $0.key < $1.key }) {
            let policy = request.policies[fan] ?? .system
            // The unlock takes all fans away from macOS. With it on, a fan on Auto keeps turning at its minimum, and whether the
            // firmware still raises it on a hot Mac is not known. So while another fan is held, it gets the macOS floor from here.
            if policy == .system, !usesUnlock, !manualFans.contains(fan) { continue }
            // A curve with no temperature yet has nothing to command, and manual mode without a target would leave the
            // fan wherever unlocking put it. While boosting, the boost alone is a target.
            if case .curve = policy, control == nil, !boosting { continue }
            // Every tick until accepted, whatever the policy. A curve only produces output when its target changes,
            // which is too rare to get through the seconds of refusals after unlocking.
            if !manualFans.contains(fan), !enterManual(fan: fan) {
                if !isControlling { return }
                continue
            }
            let floorSpeed = CurveMath.rpm(percent: floor, minimum: limits.minimum, maximum: limits.maximum)
            if emergency {
                command(fan: fan, rpm: limits.maximum, immediate: true)
                continue
            }
            switch policy {
            case .system:
                command(fan: fan, rpm: floorSpeed)
            case .maximum:
                command(fan: fan, rpm: limits.maximum, immediate: true)
            case let .constant(percent):
                // The fixed speed is its own ceiling, so protection adds nothing here; the macOS minimum and the last resort
                // still apply.
                command(fan: fan, rpm: max(CurveMath.rpm(percent: percent, minimum: limits.minimum, maximum: limits.maximum), floorSpeed))
            case let .curve(curve):
                if let control { followCurve(curve, fan: fan, limits: limits, response: request.response ?? .normal, control: control, now: now) }
                // The floor is not part of the ramp: how calm the owner wants the curve must not slow it down.
                let goal = max(curveGoals[fan] ?? limits.minimum, floorSpeed)
                if boosting {
                    let current = CurveMath.percent(rpm: goal, minimum: limits.minimum, maximum: limits.maximum)
                    let top = curve.points.map(\.percent).max() ?? 100
                    // Never below where the curve and the floor already are, never above the curve's top point.
                    let percent = max(current, min(top, supervisor.boosted(current)))
                    command(fan: fan, rpm: CurveMath.rpm(percent: percent, minimum: limits.minimum, maximum: limits.maximum), immediate: true)
                } else {
                    // Sent every tick, because slewing takes several ticks to reach a goal the ramp reports only once.
                    command(fan: fan, rpm: goal, slewUp: max(timing.slewPerSecond, (request.response ?? .normal).rampUpPerSecond))
                }
            }
        }
        if !manualFans.isEmpty { clearFaultMessage() }
    }

    private func followCurve(_ curve: FanCurve, fan: Int, limits: FanLimits, response: FanResponse, control: Double, now: TimeInterval) {
        var ramp: FanRamp
        if let running = ramps[fan] {
            ramp = running
        } else {
            var tuning = FanRamp.Tuning()
            tuning.rampUpPerSecond = response.rampUpPerSecond
            if let speed = currentSpeed(fan: fan, limits: limits) {
                ramp = FanRamp(tuning: tuning, from: speed, now: now)
                curveGoals[fan] = speed
            } else {
                ramp = FanRamp(tuning: tuning)
            }
        }
        let next = ramp.step(temperature: control, now: now) { temperature in
            CurveMath.rpm(percent: CurveMath.percent(at: temperature, curve: curve), minimum: limits.minimum, maximum: limits.maximum)
        }
        ramps[fan] = ramp
        if let next { curveGoals[fan] = next }
    }

    private func needsTemperatures(_ request: FanRequest) -> Bool {
        inputs.fanLimits.keys.contains { fan in
            switch request.policies[fan] ?? .system {
            case .maximum: false
            case .system: usesUnlock
            case .constant, .curve: true
            }
        }
    }

    private func isAtMaximum(fan: Int, limits: FanLimits, _ request: FanRequest) -> Bool {
        request.policies[fan] == .maximum || (manualFans.contains(fan) && (targets[fan] ?? 0) >= limits.maximum - 1)
    }

    /// A fan that was set to Auto while another stays under control. Tried every tick, because a refusal would otherwise
    /// leave the fan in manual mode for good.
    private func handBackSingleFans(_ request: FanRequest) {
        guard !usesUnlock else { return }
        let leaving = manualFans.filter { (request.policies[$0] ?? .system) == .system }
        guard !leaving.isEmpty else { return }
        for fan in leaving { returnToSystem(fan: fan) }
        persistJournal()
    }

    /// At the bottom of a curve macOS has the fans, so they can stop. Never weaker than macOS, because it is macOS.
    /// Only when every controlled fan is there: the unlock is shared, and with it on, firmware keeps all fans turning.
    private func decideAuto(_ request: FanRequest, control: Double, boosting: Bool, now: TimeInterval) {
        var limit = Double.infinity
        for (fan, policy) in request.policies where policy != .system && inputs.fanLimits[fan] != nil {
            guard case let .curve(curve) = policy, let end = CurveMath.autoLimit(curve) else {
                autoUntil = nil
                return
            }
            limit = min(limit, end)
        }
        guard limit.isFinite, !boosting else {
            autoUntil = nil
            coolSince = nil
            return
        }
        defer { autoDecided = true }
        if autoUntil != nil || !autoDecided {
            autoUntil = control <= limit ? limit : nil
            coolSince = nil
            return
        }
        guard control <= limit - timing.autoReturnMargin else {
            coolSince = nil
            return
        }
        let since = coolSince ?? now
        coolSince = since
        if now - since >= timing.autoReturnHold {
            autoUntil = limit
            coolSince = nil
        }
    }

    /// Firmware or another tool can take a fan back after a write has been confirmed. Observed on Mac16,8: `F1Md` fell
    /// to 0 just after unlocking. So what we hold is re-read every tick, re-asserted a few times, then given up on.
    private func verifyHeldFans() {
        for fan in manualFans.sorted() where clockNow - (writtenAt[fan] ?? -.infinity) >= timing.readBackSettle {
            let modeHeld = mode(fan) == FanModeValue.manual
            var targetHeld = true
            if let target = targets[fan], let actual = port.read(FanKeys.target(fan)) {
                targetHeld = abs(actual - target) <= 1
            }
            guard modeHeld, targetHeld else {
                let recent = (drifts[fan] ?? []).filter { $0 > clockNow - timing.driftWindow } + [clockNow]
                drifts[fan] = recent
                guard recent.count <= timing.maxReasserts else {
                    fault("Fan \(fan + 1) did not stay under manual control. macOS or another tool took it back, so fans went back to system control.")
                    return
                }
                if !modeHeld, keys.hasUnlock, port.read(KeyWhitelist.unlock) != 1 {
                    // The unlock went as well, or this Mac took manual mode without it and did not keep it. The fan is taken
                    // again from the start, which waits for the unlock.
                    needsUnlock = true
                    forget(fan: fan, keepsRecord: true)
                    continue
                }
                if !modeHeld { _ = writer.attempt(.fanMode(fan: fan, value: FanModeValue.manual)) }
                if let target = targets[fan] { _ = writer.attempt(.fanTarget(fan: fan, rpm: target)) }
                writtenAt[fan] = clockNow
                continue
            }
            guard checkTurning(fan: fan) else { return }
        }
    }

    /// The speed a fan reports is the only sign that it follows. One that stands still, or a Mac that does not publish the
    /// speed, cannot be controlled safely.
    private func checkTurning(fan: Int) -> Bool {
        guard let limits = inputs.fanLimits[fan], let target = targets[fan], target > 0,
              let speed = port.read(FanKeys.actual(fan)), speed < limits.minimum / 2 else {
            standstillSince[fan] = nil
            return true
        }
        let since = standstillSince[fan] ?? clockNow
        standstillSince[fan] = since
        guard clockNow - since >= timing.standstillAfter else { return true }
        fault("Fan \(fan + 1) should turn at \(Int(target)) rpm but reports \(Int(speed)), so fans went back to system control.")
        return false
    }

    private func staleControllerReason(now: TimeInterval) -> String? {
        if let disconnectedAt, now - disconnectedAt >= timing.disconnectGrace {
            return "The app disconnected, so fans went back to system control."
        }
        if let lastHeartbeat, now - lastHeartbeat >= timing.heartbeatTimeout, now >= graceUntil ?? 0 {
            return "The app stopped responding, so fans went back to system control."
        }
        return nil
    }

    /// Cores and a GPU that are switched off report nothing. While the CPU can be read, that means cool and not a lost
    /// sensor, so the CPU stands in.
    private func controlValue(_ sensor: ControlSensor, readings: [SensorReading], summary: TemperatureSummary) -> Double? {
        let cpu = summary.cpuAverage ?? summary.coveredCPU
        let value: Double?
        switch sensor {
        case let .custom(ids, useAverage):
            let wanted = Set(ids)
            let values = readings.filter { wanted.contains($0.id.rawValue) }.map(\.value)
            if values.isEmpty {
                // One that is not known yet has been asleep since the helper started.
                value = ids.contains { inputs.group(of: SensorID(rawValue: $0)).map(SensorPlausibility.isDie) ?? true } ? cpu : nil
            } else {
                value = useAverage ? values.reduce(0, +) / Double(values.count) : values.max()
            }
        case .cpuAverage, .performanceAverage, .gpu: value = summary.value(for: sensor) ?? cpu
        case .cpuHottest, .hottest: value = summary.value(for: sensor) ?? summary.coveredCPU
        case .ssd, .battery: value = summary.value(for: sensor)
        }
        guard let value, SensorCatalog.isPlausible(value, kind: .temperature) else { return nil }
        return value
    }

    // MARK: Fan writes

    /// Clamped here as well as in the curve math: this is the last stop before hardware. Invariant 5.
    /// Speed changes slew from where the fan is now. Only cooling that must not wait, such as Max, is immediate.
    private func command(fan: Int, rpm: Double, immediate: Bool = false, slewUp: Double? = nil) {
        guard let limits = inputs.fanLimits[fan], rpm.isFinite else { return }
        let clamped = min(max(rpm, limits.minimum), limits.maximum)
        let next = immediate ? clamped : slewed(fan: fan, toward: clamped, limits: limits, up: slewUp ?? timing.slewPerSecond)
        lastSlew[fan] = clockNow
        guard targets[fan] != next else { return }
        // Read-back is checked on the next tick by `verifyHeldFans`: on Mac16,8 a target can take over 150 ms to read
        // back as written, even though the fan obeys it. Failing here would hand back a fan that is working.
        _ = writer.attempt(.fanTarget(fan: fan, rpm: next))
        targets[fan] = next
        writtenAt[fan] = clockNow
    }

    private func currentSpeed(fan: Int, limits: FanLimits) -> Double? {
        targets[fan] ?? port.read(FanKeys.actual(fan)).map { min(max($0, limits.minimum), limits.maximum) }
    }

    private func slewed(fan: Int, toward target: Double, limits: FanLimits, up: Double) -> Double {
        guard let current = currentSpeed(fan: fan, limits: limits) else { return target }
        let elapsed = min(max(clockNow - (lastSlew[fan] ?? clockNow - 1), 0), 1)
        return current + min(max(target - current, -timing.slewPerSecond * elapsed), up * elapsed)
    }

    private func enterManual(fan: Int) -> Bool {
        guard let current = mode(fan) else {
            fault("Could not read the current fan mode, so fan control stopped.")
            return false
        }
        // Another tool can have taken a fan while macOS was supposed to have them.
        if let other = foreignFans.first {
            fault(RequestError.heldByAnotherProgram(other).message)
            return false
        }
        var updated = journal
        // Always 0, whatever it reads now. Firmware rests at 0, and a 1 is our own last unlock, still reading back late
        // or left behind. Recording it as the original made every later release "restore" the unlock, and with it on,
        // firmware keeps the fans at minimum speed even on a cool Mac with this app gone (owner report, 2026-12-22).
        if keys.hasUnlock { updated.originalUnlock = 0 }
        // Unlocking changes the mode of every fan, so all are recorded while they still show their real values.
        for other in inputs.fanLimits.keys where updated.originalFanModes[other] == nil {
            if let value = mode(other) { updated.originalFanModes[other] = value }
        }
        // The record reaches disk before the first write, so a crash right after it can still be undone.
        guard updated == journal || journalStore.save(updated) else {
            fault("Could not save the restore record, so fan control stopped.")
            return false
        }
        journal = updated
        if keys.hasUnlock, port.read(KeyWhitelist.unlock) != 1 {
            // Some Macs take manual mode without the unlock they have, which saves seconds. Mac16,8 refuses it at rest. Just
            // after a hand-back the mode is about to change by itself, so an answer then would mean nothing.
            if !needsUnlock, current == FanModeValue.firmware {
                if claim(fan: fan) { return true }
                needsUnlock = true
            }
            // Once per tick, however many fans are waiting on it.
            if lastUnlockAttempt != clockNow {
                lastUnlockAttempt = clockNow
                unlockPendingSince = clockNow
                _ = writer.attempt(.unlockFans(true))
            }
            if port.read(KeyWhitelist.unlock) != 1 {
                return settleOrFault("Enabling manual fan control did not take effect.")
            }
        }
        if keys.hasUnlock {
            unlockPendingSince = nil
            usesUnlock = true
        }
        return claim(fan: fan) || settleOrFault("The hardware refused manual mode on fan \(fan + 1).")
    }

    /// Writes manual mode once. If it was accepted but does not show yet, it can still arrive later, also after the fan was
    /// given back, so that is remembered.
    private func claim(fan: Int) -> Bool {
        guard writer.accepted(.fanMode(fan: fan, value: FanModeValue.manual)) else { return false }
        guard mode(fan) == FanModeValue.manual else {
            modePendingSince[fan] = clockNow
            return false
        }
        modePendingSince[fan] = nil
        manualFans.insert(fan)
        writtenAt[fan] = clockNow
        releaseFailures = 0
        // Another fan may still be refused for a moment, and gets its own window from its first refusal.
        unlockRequestedAt = nil
        return true
    }

    /// Refusals right after unlocking are normal, and the next tick tries again. Beyond the window, they are a failure.
    private func settleOrFault(_ message: String) -> Bool {
        let started = unlockRequestedAt ?? clockNow
        unlockRequestedAt = started
        if clockNow - started >= timing.unlockSettle {
            fault(message + " Fans went back to system control.")
        }
        return false
    }

    /// Fans go back to macOS, and control is tried again a few times. Hardware that is busy for a while must not end control
    /// for good, and one that keeps refusing must not be tried for ever.
    private func fault(_ message: String) {
        if let lastFaultAt, clockNow - lastFaultAt > timing.faultMemory { faultCount = 0 }
        lastFaultAt = clockNow
        guard faultCount < timing.faultRetries.count else {
            endControl(message)
            return
        }
        let delay = timing.faultRetries[faultCount]
        let text = message + " Next try in \(Int(delay / 60)) min."
        faultCount += 1
        releaseAllFans()
        beginControl(now: clockNow)
        fanFaulted = true
        retryAt = clockNow + delay
        faultMessage = text
        lastError = text
    }

    /// The fault is over once control works again. An error from something else stays.
    private func clearFaultMessage() {
        if lastError == faultMessage { lastError = nil }
        faultMessage = nil
    }

    private func releaseAllFans() {
        guard !journal.originalFanModes.isEmpty || journal.originalUnlock != nil else { return }
        for fan in journal.originalFanModes.keys.sorted() { returnToSystem(fan: fan) }
        finishFanRelease()
    }

    /// Mode 0 on every Mac, never the value from before: the 3 a fan rests at is refused as a command, and a manual mode from
    /// before was nobody's wish any more, because a fan that another program holds is not taken over in the first place.
    /// Where there is an unlock, the working order is mode 0, then re-lock, after which the firmware manages the mode itself.
    private func returnToSystem(fan: Int) {
        guard journal.originalFanModes[fan] != nil else { return }
        if let mode = mode(fan), mode != FanModeValue.manual {
            // A fan that is not in manual mode has nothing to hand back, and the hardware refuses the write anyway.
            guard let since = modePendingSince[fan], clockNow - since < timing.unlockSettle else {
                forget(fan: fan)
                return
            }
            _ = writer.accepted(.fanMode(fan: fan, value: FanModeValue.system))
            return
        }
        if case .success = writer.perform(.fanMode(fan: fan, value: FanModeValue.system)) {
            forget(fan: fan)
        } else if releaseFailures >= timing.releaseFailuresBeforeMaximum / 2 {
            // Brief refusals are normal while hardware changes state, so only a lasting one is reported.
            lastError = "Fan \(fan + 1) did not confirm its return to system control. Retrying."
        }
    }

    private func forget(fan: Int, keepsRecord: Bool = false) {
        if !keepsRecord { journal.originalFanModes[fan] = nil }
        manualFans.remove(fan)
        targets[fan] = nil
        lastSlew[fan] = nil
        writtenAt[fan] = nil
        modePendingSince[fan] = nil
        standstillSince[fan] = nil
    }

    /// Re-locks once no fan is manual, then clears the journal if nothing is left to undo. A fan that will not return
    /// must not stay at a low manual speed with nothing watching it, so after a few tries it goes to maximum.
    private func finishFanRelease() {
        guard journal.originalFanModes.isEmpty else {
            _ = journalStore.save(journal)
            releaseFailures += 1
            if releaseFailures >= timing.releaseFailuresBeforeMaximum { sendStuckFansToMaximum() }
            return
        }
        releaseFailures = 0
        unlockRequestedAt = nil
        if journal.originalUnlock != nil {
            let unlock = port.read(KeyWhitelist.unlock)
            // An unlock takes seconds to show. Until it has been seen, a 0 here may only be the old value, and leaving it at
            // that let the unlock arrive afterwards with nobody left to undo it. So 0 is written until that time is over.
            if unlock == 1 { unlockPendingSince = nil }
            let pending = unlockPendingSince.map { clockNow - $0 < timing.unlockSettle } ?? false
            var locked = unlock == 0
            // Reads back late as well, so the next tick's read is what confirms it.
            if !locked || pending { locked = writer.attempt(.unlockFans(false)) }
            if locked, !pending {
                journal.originalUnlock = nil
                unlockPendingSince = nil
            }
        }
        usesUnlock = journal.originalUnlock != nil
        persistJournal()
    }

    /// Before sleep and exit nobody is left to try again on the next tick, so the tries happen here.
    private func finishHandBack() {
        let step = 0.5
        var waited = 0.0
        while !journal.originalFanModes.isEmpty || journal.originalUnlock != nil, waited < timing.finalHandBack {
            pause(step)
            waited += step
            clockNow += step
            releaseAllFans()
        }
        // A late write shows within seconds. Nothing did in all this time, so there is nothing left to watch for, and the record
        // goes, unless the hardware still says that a fan or the unlock is on.
        guard waited >= timing.finalHandBack else { return }
        unlockPendingSince = nil
        modePendingSince = [:]
        releaseAllFans()
    }

    private func sendStuckFansToMaximum() {
        for fan in journal.originalFanModes.keys.sorted() {
            guard let limits = inputs.fanLimits[fan], mode(fan) == FanModeValue.manual, targets[fan] != limits.maximum else { continue }
            if case .success = writer.perform(.fanTarget(fan: fan, rpm: limits.maximum)) {
                targets[fan] = limits.maximum
                lastError = "Fan \(fan + 1) would not return to system control, so it was set to maximum for safety. Restart the Mac to clear this."
            }
        }
    }

    private func persistJournal() {
        if journal.isEmpty { journalStore.remove() } else { _ = journalStore.save(journal) }
    }

    private func restoreFromJournal() {
        manualFans.formUnion(journal.originalFanModes.keys)
        releaseAllFans()
        if journal.originalChargeValue != nil {
            // Not back to normal until the hardware accepted it. If it refuses, each tick tries again.
            appliedCharge = .dischargeOnAdapter
            applyChargeAction(.allowCharging)
        }
        chargeMachine = ChargeStateMachine()
        persistJournal()
    }

    // MARK: Charge

    private func tickCharge() {
        guard chargeCapability.isAvailable, !chargeFaulted else {
            // Keeps trying to reach the safe state, and writes nothing once it is there.
            applyChargeAction(.allowCharging)
            return
        }
        if let pause = chargeRequest.pause {
            let left = pause.until?.timeIntervalSince(wallClock()) ?? ChargeStateMachine.longestPause
            let deadline = pauseDeadline ?? clockNow + min(left, ChargeStateMachine.longestPause)
            pauseDeadline = deadline
            if clockNow >= deadline { endPause() }
        }
        let battery = inputs.battery()
        guard inhibitHasEffect(battery) else {
            chargeFailure(chargeRequest.pause == nil
                ? "Charging did not stop as expected, so the charge limit was turned off."
                : "Charging did not stop as expected, so the pause was ended.")
            applyChargeAction(.allowCharging)
            return
        }
        let wanted = chargeMachine.update(request: chargeRequest, inputs: battery, now: wallClock(), uptime: clockNow)
        if chargeMachine.topUpFinished {
            chargeRequest.topUp = false
            _ = chargeStore.save(chargeRequest)
        }
        if chargeMachine.pauseFinished { endPause() }
        applyChargeAction(wanted)
    }

    private func endPause() {
        chargeRequest.pause = nil
        pauseDeadline = nil
        _ = chargeStore.save(chargeRequest)
    }

    /// `CHIE` does not echo what was written, so only the battery shows whether it works. Its telemetry can lag by about 35 s,
    /// so the check allows well over that. If charging starts again after it had stopped, the firmware cleared the key, for
    /// example on plugging in again, and it is written once more.
    private func inhibitHasEffect(_ battery: ChargeInputs) -> Bool {
        guard appliedCharge != .allowCharging, let isCharging = battery.isCharging else { return true }
        guard isCharging else {
            chargeStopSeen = true
            return true
        }
        if chargeStopSeen, clockNow - chargeChangedAt >= timing.inhibitRewriteAfter {
            chargeStopSeen = false
            chargeChangedAt = clockNow
            _ = writer.accepted(.chargeInhibit(value: 1))
        }
        return clockNow - chargeChangedAt < timing.inhibitEffectTimeout
    }

    /// Only allow and inhibit are mapped to a key. Discharge has no key of its own yet, so it behaves as inhibit.
    private func applyChargeAction(_ action: ChargeAction) {
        guard action != appliedCharge else { return }
        if action == .allowCharging {
            guard writeAllowCharging() else {
                chargeFailure("The hardware refused to change the charge state.")
                return
            }
            appliedCharge = action
            journal.originalChargeValue = nil
            persistJournal()
            return
        }
        if journal.originalChargeValue == nil {
            guard let original = port.read(KeyWhitelist.chargeInhibit) else {
                chargeFailure("Could not read the current charge state, so charging was left enabled.")
                return
            }
            journal.originalChargeValue = original
            guard journalStore.save(journal) else {
                journal.originalChargeValue = nil
                chargeFailure("Could not save the restore record, so charging was left enabled.")
                return
            }
        }
        guard writer.accepted(.chargeInhibit(value: 1)) else {
            if appliedCharge == .allowCharging {
                // Nothing was changed, so there is nothing to undo.
                journal.originalChargeValue = nil
                persistJournal()
            }
            chargeFailure("The hardware refused to change the charge state.")
            return
        }
        appliedCharge = action
        chargeChangedAt = clockNow
        chargeStopSeen = false
    }

    /// Back to 0, not to the saved value: firmware sets other bits briefly, such as 0x10 on plugging in. Tried a few times,
    /// because before sleep there is no next tick.
    private func writeAllowCharging() -> Bool {
        for attempt in 0..<5 {
            if attempt > 0 { pause(0.1) }
            if writer.accepted(.chargeInhibit(value: 0)) { return true }
        }
        return false
    }

    /// A pause that failed is over. Left in place it would be shown as running for good.
    private func chargeFailure(_ message: String) {
        if !chargeFaulted { failedCharge = chargeRequest }
        chargeFaulted = true
        lastError = message
        if chargeRequest.pause != nil { endPause() }
    }

    // MARK: Validation

    public enum RequestError: Error, Equatable, Sendable {
        case unavailable
        case unknownFan(Int)
        case invalidCurve(CurveError)
        case invalidPercent
        case storageFailed
        case blocked(String)
        case heldByAnotherProgram(Int)

        /// A sentence the app can show as written.
        public var message: String {
            switch self {
            case .unavailable: "This control is not available on this Mac."
            case let .unknownFan(fan): "Fan \(fan + 1) does not exist."
            case .invalidCurve: "The curve is not valid."
            case .invalidPercent: "The speed is out of range."
            case .storageFailed: "The setting could not be saved."
            case let .blocked(tool): "The background helper of \(tool) is running. Stop it before using this control."
            case let .heldByAnotherProgram(fan):
                "Another program holds fan \(fan + 1) in manual mode. Quit it or restart the Mac, then try again."
            }
        }
    }

    /// Everything from the app is untrusted here, verified client or not.
    public static func validate(
        _ request: FanRequest, limits: [Int: FanLimits], chip: ChipThermals = .conservative
    ) -> Result<FanRequest, RequestError> {
        var request = request
        request.protection = request.protection?.clamped(for: chip)
        for (fan, policy) in request.policies {
            guard limits[fan] != nil else { return .failure(.unknownFan(fan)) }
            switch policy {
            case let .constant(percent):
                guard percent.isFinite, (0...100).contains(percent) else { return .failure(.invalidPercent) }
            case let .curve(curve):
                if case let .failure(error) = CurveMath.validate(curve) { return .failure(.invalidCurve(error)) }
            case .system, .maximum:
                break
            }
        }
        return .success(request)
    }
}
