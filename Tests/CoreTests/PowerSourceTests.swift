@testable import Core
import XCTest

/// SMC whose keys have a type and raw bytes, or a number that is stored as `flt `.
private final class FakeSMC: SMCReading, @unchecked Sendable {
    private let values: [String: (type: FourCC, bytes: [UInt8])]

    init(_ numbers: [String: Double], raw: [String: (FourCC, [UInt8])] = [:]) {
        values = numbers.mapValues { number in
            let bits = Float32(number).bitPattern
            return ("flt ", (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
        }.merging(raw.mapValues { (type: $0.0, bytes: $0.1) }) { $1 }
    }

    func keyCount() throws(SMCError) -> Int { values.count }
    func key(at index: Int) throws(SMCError) -> SMCKey { throw .keyNotFound("\(index)") }

    func info(for key: SMCKey) throws(SMCError) -> SMCKeyInfo {
        guard let value = values[key.description] else { throw .keyNotFound(key.description) }
        return SMCKeyInfo(size: value.bytes.count, type: value.type, attributes: 0x80)
    }

    func read(_ key: SMCKey) throws(SMCError) -> SMCRawValue {
        let info = try info(for: key)
        return SMCRawValue(info: info, bytes: values[key.description]?.bytes ?? [])
    }
}

final class DesktopPowerTests: XCTestCase {
    private func watts(_ values: [String: Double]) -> Double? {
        DesktopPowerReader(smc: FakeSMC(values))?.sample()?.flow?.systemWatts
    }

    func testTheFirstKeyInUseCounts() {
        XCTAssertEqual(watts(["PSTR": 11.5, "PDTR": 13]) ?? 0, 11.5, accuracy: 0.01)
        XCTAssertEqual(watts(["PDTR": 13]) ?? 0, 13, accuracy: 0.01)
        XCTAssertEqual(watts(["PSTR": 0, "PDTR": 0, "PD0R": 38]) ?? 0, 38, accuracy: 0.01, "Mac Studio")
    }

    func testNoFigureMeansNoReader() {
        XCTAssertNil(DesktopPowerReader(smc: FakeSMC([:])))
        XCTAssertNil(DesktopPowerReader(smc: FakeSMC(["PSTR": 0])))
        XCTAssertNil(DesktopPowerReader(smc: FakeSMC(["PSTR": -5, "PDTR": 1e6])))
    }
}

final class BatteryByteOrderTests: XCTestCase {
    func testTheRegistryVoltageDecides() {
        XCTAssertEqual(SMCByteOrder.ofBattery(voltage: [0xC2, 0x2F], millivolts: 12226), .little, "as on Mac16,8")
        XCTAssertEqual(SMCByteOrder.ofBattery(voltage: [0x2F, 0xC2], millivolts: 12240), .big)
        XCTAssertEqual(SMCByteOrder.ofBattery(voltage: [0xC2, 0x2F], millivolts: nil), .little)
    }

    /// 12226 mV and -500 mA, on battery.
    func testBothOrdersGiveTheSamePower() throws {
        let numbers = ["PDTR": 0.0, "AC-W": -1.0]
        let little = FakeSMC(numbers, raw: ["B0AV": ("ui16", [0xC2, 0x2F]), "B0AC": ("si16", [0x0C, 0xFE])])
        let big = FakeSMC(numbers, raw: ["B0AV": ("ui16", [0x2F, 0xC2]), "B0AC": ("si16", [0xFE, 0x0C])])
        for smc in [little, big] {
            let reader = try XCTUnwrap(LivePowerReader(smc: smc, batteryMillivolts: 12230))
            XCTAssertEqual(reader.sample()?.flow?.systemWatts ?? 0, 6.113, accuracy: 0.001)
        }
    }
}

final class BatteryFallbackTests: XCTestCase {
    private func battery(_ changes: [String: Any], listed: Int? = nil) -> BatterySnapshot? {
        BatteryReader.parse(["BatteryInstalled": true].merging(changes) { $1 }, temperature: nil, listedPercent: { listed })
    }

    func testABatteryCountedInMilliampereHours() {
        XCTAssertEqual(battery(["CurrentCapacity": 4100, "MaxCapacity": 5000])?.percent, 82)
        XCTAssertEqual(battery(["CurrentCapacity": 4100, "MaxCapacity": 5000], listed: 84)?.percent, 84, "what macOS shows")
        XCTAssertEqual(battery(["CurrentCapacity": 5010, "MaxCapacity": 5000])?.percent, 100)
        XCTAssertNil(battery(["CurrentCapacity": 4100, "MaxCapacity": 0]))
        XCTAssertEqual(battery(["CurrentCapacity": 76, "MaxCapacity": 100], listed: 12)?.percent, 76, "Apple Silicon has percent already")
    }

    func testTemperatureTakesTheFirstSourceThereIs() {
        func temperature(_ registry: Any?, _ smc: [String: Double]) -> Double? {
            BatteryReader.temperature(registry: registry) { smc[$0.description] }
        }
        XCTAssertEqual(temperature(3050, ["TB0T": 31, "TB1T": 32]), 31)
        XCTAssertEqual(temperature(3050, ["TB1T": 32]), 30.5)
        XCTAssertEqual(temperature(nil, ["TB0T": 0, "TB1T": 32, "TB2T": 33]), 32)
        XCTAssertEqual(temperature(nil, ["TB2T": 33]), 33)
        XCTAssertNil(temperature(nil, [:]))
        XCTAssertNil(temperature(-920_000, ["TB0T": -9200]))
    }

    func testAMacWithoutPowerFiguresSaysSo() {
        let base: [String: Any] = ["CurrentCapacity": 50, "Voltage": 12000, "InstantAmperage": -500]
        XCTAssertEqual(battery(base)?.flow, .onBattery(systemWatts: 6), "the battery's own output is the whole load")
        XCTAssertEqual(battery(base.merging(["ExternalConnected": true]) { $1 })?.flow, .notPublished)
        let halfway: [String: Any] = ["ExternalConnected": true, "PowerTelemetryData": ["SystemLoad": 8000, "SystemPowerIn": 0, "BatteryPower": -8000]]
        XCTAssertEqual(battery(base.merging(halfway) { $1 })?.flow, .inconsistent, "just plugged in: the figures come later")
        XCTAssertNil(PowerFlow.notPublished.systemWatts)
    }

    func testTheBatteryRowUsesAnotherSensorWhenTheFirstIsMissing() {
        func row(_ keys: [String]) -> SensorID? {
            SensorCuration.curated(from: keys.map { SensorDescriptor(id: SensorID(rawValue: "smc:\($0)"), name: $0, group: .battery, kind: .temperature) }).first?.id
        }
        XCTAssertEqual(row(["TB1T", "TB0T"]), .smc("TB0T"))
        XCTAssertEqual(row(["TB2T", "TB1T"]), .smc("TB1T"))
        XCTAssertNil(row(["TBXT"]))
    }
}

final class EnergyModeSourceTests: XCTestCase {
    func testAUPSDoesNotChangeTheAdapterMode() {
        let custom = "Battery Power:\n lowpowermode         0\nAC Power:\n lowpowermode         1\nUPS Power:\n lowpowermode         0\n"
        let state = EnergyControl.parse(custom: custom, capabilities: "")
        XCTAssertEqual(state.modes, [.battery: .automatic, .adapter: .lowPower])
    }
}
