@testable import Core
import XCTest

private struct OneBattery: BatteryReading {
    func sample() -> BatterySnapshot? {
        BatterySnapshot(
            percent: 50, state: .discharging, externalConnected: false, fullyCharged: false, minutesToEmpty: nil, minutesToFull: nil,
            cycleCount: nil, designCapacity: nil, fullChargeCapacity: nil, voltage: nil, amperage: nil, temperature: nil,
            adapter: nil, flow: .onBattery(systemWatts: 10)
        )
    }
}

private final class Batches: @unchecked Sendable {
    private let lock = NSLock()
    private var batteries = 0
    var count: Int { lock.withLock { batteries } }
    func add(_ batch: SampleBatch) { if batch.battery != nil { lock.withLock { batteries += 1 } } }
}

final class DisplaySleepSamplingTests: XCTestCase {
    func testOnlyWhatMustGoOnIsSampledAndSlowly() async {
        let engine = SamplingEngine(readers: HardwareReaders()) { _ in }
        await engine.setDemands(
            owner: "alerts",
            [SampleDemand(sources: [.temperatureSummary], interval: 30), SampleDemand(sources: [.battery], interval: 60)],
            whileDisplaysSleep: true
        )
        await engine.setDemands(owner: "widgets", [SampleDemand(sources: [.cpu], interval: 2)])
        _ = await engine.register(SampleDemand(sources: [.fans], interval: 2))

        await engine.setDisplaysAsleep(true)
        var planned = await engine.plannedIntervals
        XCTAssertEqual(planned, [.temperatureSummary: 60, .battery: 60])
        await engine.setRateMultiplier(2)
        planned = await engine.plannedIntervals
        XCTAssertEqual(planned, [.temperatureSummary: 60, .battery: 60], "Low Power Mode does not slow it further")
        await engine.setRateMultiplier(1)

        await engine.setPaused(true)
        planned = await engine.plannedIntervals
        XCTAssertEqual(planned, [:], "nothing runs while the Mac sleeps")

        await engine.setPaused(false)
        await engine.setDisplaysAsleep(false)
        planned = await engine.plannedIntervals
        XCTAssertEqual(Set(planned.keys), [.temperatureSummary, .battery, .cpu, .fans])
    }

    func testAPowerSourceChangeIsReadEvenWhenNothingAsksForTheBattery() async {
        let batches = Batches()
        let engine = SamplingEngine(readers: HardwareReaders(battery: OneBattery())) { batches.add($0) }
        await engine.setDisplaysAsleep(true)
        await engine.expedite(.battery)
        XCTAssertEqual(batches.count, 1)
        await engine.setPaused(true)
        await engine.expedite(.battery)
        XCTAssertEqual(batches.count, 1)
    }
}
