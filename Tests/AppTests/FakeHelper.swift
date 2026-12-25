import Core
import Foundation
import Shared

/// Answers like the helper, without hardware. The real helper may be installed on the Mac that runs the tests, and must
/// never hear from one. Everything happens on the main thread, because `HelperClient` calls from there.
final class FakeHelper: NSObject, HelperXPC, @unchecked Sendable {
    enum Behavior { case answers, isSilent, refuses }

    var behavior = Behavior.answers
    /// Silence for requests only, as when the helper is busy.
    var ignoresRequests = false
    var status = HelperStatus(
        protocolVersion: helperProtocolVersion, fanCapability: .available, chargeCapability: .available, fanRequest: nil,
        chargeRequest: .off, chargeAction: .allowCharging, fansUnderControl: [], targets: [:], supervisorReason: nil, lastError: nil
    )
    var energy: [PowerSource: EnergyMode] = [.adapter: .automatic, .battery: .automatic]
    var refusesEnergy = false
    private(set) var fanRequests: [FanRequest] = []
    private(set) var chargeRequests: [ChargeRequest] = []
    private(set) var energyRequests: [EnergyRequest] = []
    private(set) var chargeLimits: [Int] = []

    /// As `EnergyControl.read` would report it.
    var energyState: EnergyControl.State {
        var state = EnergyControl.State()
        state.modes = energy
        state.supportsHighPower = true
        return state
    }

    private func answer(_ reply: (Data?) -> Void, error: String? = nil) {
        guard behavior != .isSilent else { return reply(nil) }
        reply(try? JSONEncoder().encode(HelperReply(status: status, error: error)))
    }

    private func receive<Request: Decodable>(_ data: Data, _ reply: (Data?) -> Void, _ accept: (Request) -> Void) {
        guard behavior != .isSilent, !ignoresRequests, let request = try? JSONDecoder().decode(Request.self, from: data) else { return reply(nil) }
        accept(request)
        answer(reply, error: behavior == .refuses ? "Not on this Mac." : nil)
    }

    func status(reply: @escaping @Sendable (Data?) -> Void) { answer(reply) }

    func applyFans(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        receive(request, reply) { (request: FanRequest) in
            fanRequests.append(request)
            if behavior == .answers { status.fanRequest = request }
        }
    }

    func applyCharge(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        receive(request, reply) { (request: ChargeRequest) in
            chargeRequests.append(request)
            if behavior == .answers { status.chargeRequest = request }
        }
    }

    func applyEnergy(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        guard behavior != .isSilent, !ignoresRequests, let request = try? JSONDecoder().decode(EnergyRequest.self, from: request) else { return reply(nil) }
        energyRequests.append(request)
        if !refusesEnergy { energy[request.source] = request.mode }
        answer(reply, error: refusesEnergy ? "macOS did not accept the energy mode." : nil)
    }

    func applyChargeLimit(_ request: Data, reply: @escaping @Sendable (Data?) -> Void) {
        receive(request, reply) { (request: ChargeLimitRequest) in chargeLimits.append(request.limit) }
    }

    func heartbeat() {}

    func restoreDefaults(reply: @escaping @Sendable (Data?) -> Void) {
        guard behavior == .answers else { return answer(reply) }
        status.fanRequest = nil
        status.chargeRequest = .off
        answer(reply)
    }
}

struct TwoFans: FanReading {
    let fanCount = 2
    func sample() -> [FanSnapshot] { [] }
}

/// Models around a fake helper, as the app puts them together.
@MainActor
struct TestBench {
    let defaults: MemoryDefaults
    let settings: AppSettings
    let store = MonitorStore(readers: HardwareReaders(fans: TwoFans()))
    let helper = FakeHelper()
    let tools = FakeTools()
    let control: ControlModel
    let tweaks: TweaksModel
    let scenarios: ScenarioModel

    init(_ defaults: MemoryDefaults = MemoryDefaults(), _ prepare: (AppSettings) -> Void = { _ in }) {
        self.defaults = defaults
        settings = AppSettings(defaults: defaults)
        prepare(settings)
        let (helper, tools) = (helper, tools)
        control = ControlModel(settings: settings, store: store, helper: HelperClient(standIn: helper), detectConflicts: { tools.found })
        control.uninstall = { _ in false }
        tweaks = TweaksModel(control: control, defaults: defaults, store: NoPreferences())
        scenarios = ScenarioModel(settings: settings, control: control, tweaks: tweaks, defaults: defaults, readEnergy: { helper.energyState })
    }

    var held: [Int: FanPolicy]? { helper.status.fanRequest?.policies }

    /// As the battery sample after plugging in or unplugging reports it.
    func plugIn(_ external: Bool) {
        let root: [String: Any] = ["BatteryInstalled": true, "CurrentCapacity": 60, "MaxCapacity": 100, "ExternalConnected": external]
        store.battery.current = BatteryReader.parse(root, temperature: nil)
        control.powerSourceChanged()
    }

    /// Waits until something is true, because requests go out in tasks of their own.
    func wait(_ seconds: Double = 5, until condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Long enough for anything that is going to be sent to be sent.
    func settle() async { try? await Task.sleep(for: .milliseconds(500)) }
}

final class FakeTools: @unchecked Sendable {
    private let lock = NSLock()
    private var value: [ToolConflict] = []
    var found: [ToolConflict] {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }

    static let fanTool = ToolConflict(tool: KnownTool(name: "Other", label: "other.fans", controls: [.fans]), isRunning: true)
}

struct NoPreferences: PreferenceStoring {
    func value(_ key: PreferenceKey) -> TweakValue? { nil }
    func set(_ key: PreferenceKey, to value: TweakValue?) -> Bool { false }
    func isManaged(_ key: PreferenceKey) -> Bool { false }
}
