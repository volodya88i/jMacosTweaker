import Core
import Foundation
@testable import HelperCore
import Shared

/// The app, the helper and the hardware together, one second at a time.
final class Bench {
    static let minimum = 2317.0
    static let maximum = 7826.0

    let port: MockPort
    let inputs = MockInputs()
    let journal = MemoryStore()
    let charge = MemoryStore()
    let core: ControlCore
    private(set) var now: TimeInterval = 0

    init(port: MockPort = MockPort(), chip: ChipThermals = .conservative, blockingTool: @escaping @Sendable (ControlArea) -> KnownTool? = { _ in nil }) {
        self.port = port
        core = makeCore(port: port, inputs: inputs, journal: journal, charge: charge, chip: chip, blockingTool: blockingTool)
        core.start(now: 0)
        core.clientConnected(testClient, now: 0)
    }

    @discardableResult
    func apply(_ request: FanRequest) -> ControlCore.RequestError? {
        if case let .failure(error) = core.applyFans(request, from: testClient, now: now) { return error }
        return nil
    }

    /// `each` runs before every tick, for hardware that changes on its own.
    func run(_ seconds: Int, cpu: Double? = nil, each: () -> Void = {}) {
        if let cpu { inputs.cpu = cpu }
        for _ in 0..<seconds {
            now += 1
            port.firmwareTick()
            each()
            core.heartbeat(from: testClient, now: now)
            core.tick(now: now)
        }
    }

    var status: HelperStatus { core.status(protocolVersion: 1) }
    func mode(_ fan: Int) -> Double? { port.value(FanKeys.mode(fan)) }
    func target(_ fan: Int) -> Double { port.value(FanKeys.target(fan)) ?? -1 }
    var isLocked: Bool { port.value(KeyWhitelist.unlock) == 0 }
    static func rpm(_ percent: Double) -> Double { CurveMath.rpm(percent: percent, minimum: minimum, maximum: maximum) }
}

func fans(_ first: FanPolicy, _ second: FanPolicy, sensor: ControlSensor = .cpuHottest, response: FanResponse? = nil) -> FanRequest {
    FanRequest(policies: [0: first, 1: second], sensor: sensor, response: response)
}

/// Stays at the bottom until 90 °C, so what moves the fans below that is the macOS floor.
let lazyCurve = FanCurve(points: [.init(temperature: 30, percent: 0), .init(temperature: 90, percent: 1), .init(temperature: 100, percent: 40)])
