@testable import Core
import XCTest

@MainActor
final class MissingReadingsTests: XCTestCase {
    private let ssd = SensorDescriptor(id: .smc("TH0x"), name: "SSD", group: .ssd, kind: .temperature)

    private func summary(cpu: Double? = nil, gpu: Double? = nil, covers: Bool = false) -> TemperatureSummary {
        TemperatureSummary(cpuHottest: cpu, cpuAverage: nil, gpu: gpu, ssd: 30, battery: nil, coversCPU: covers)
    }

    func testSleepingSensorsAreNotMissing() {
        let gaps = SensorsModel.gaps(summary: summary(covers: true), descriptors: [ssd], chip: ChipSensors("Apple M4 Pro"), isVirtual: false)
        XCTAssertEqual(gaps, [])
    }

    func testAMacOfUnknownKindSaysWhatIsMissing() {
        let unknown = ChipSensors("Apple M9")
        XCTAssertEqual(SensorsModel.gaps(summary: summary(), descriptors: [ssd], chip: unknown, isVirtual: false).count, 2)
        XCTAssertEqual(
            SensorsModel.gaps(summary: summary(cpu: 60, covers: true), descriptors: [ssd], chip: unknown, isVirtual: false),
            ["This Mac reports no GPU temperature this app knows."]
        )
    }

    func testAVirtualMacGetsOneSentence() {
        let gaps = SensorsModel.gaps(summary: summary(), descriptors: [], chip: ChipSensors("Apple M1 (Virtual)"), isVirtual: true)
        XCTAssertEqual(gaps, ["A virtual Mac has no temperature sensors."])
    }

    /// A desktop has a power figure and no battery.
    func testPowerDoesNotNeedABattery() {
        struct Power: LivePowerReading {
            func sample() -> LivePowerSnapshot? { LivePowerSnapshot(flow: .desktop(systemWatts: 20), accessories: []) }
        }
        var readers = HardwareReaders()
        XCTAssertFalse(MonitorStore(readers: readers).availability.isAvailable(.power))
        readers.power = Power()
        let store = MonitorStore(readers: readers)
        XCTAssertTrue(store.availability.isAvailable(.power))
        XCTAssertFalse(store.availability.isAvailable(.battery))
        store.apply({ var batch = SampleBatch(); batch.livePower = Power().sample(); return batch }())
        XCTAssertEqual(store.battery.flow?.systemWatts, 20)
    }

    func testTheLimitInForceIsAlwaysAmongTheChoices() {
        XCTAssertEqual(NativeChargeLimitPicker.options(offered: [80, 85, 90, 95, 100], limit: 70), [70, 80, 85, 90, 95, 100])
        XCTAssertEqual(NativeChargeLimitPicker.options(offered: [80, 100], limit: 80), [80, 100])
        XCTAssertEqual(NativeChargeLimitPicker.options(offered: [80, 100], limit: nil), [80, 100])
    }
}
