import Core
import XCTest

final class AppTableTests: XCTestCase {
    private func usage(_ name: String, watts: Double? = nil, cpu: Double = 0, gpu: Double = 0, memory: UInt64 = 0) -> AppUsage {
        AppUsage(app: AppIdentity(id: "/Applications/\(name).app", name: name), watts: watts, cpu: cpu, gpuShare: gpu, memory: memory)
    }

    func testEachColumnRanksByItsOwnFigure() {
        let all = [usage("A", watts: 1, cpu: 2, memory: 5), usage("B", watts: 3, cpu: 1, gpu: 1, memory: 9), usage("C", memory: 7), usage("D", watts: 1, cpu: 2)]
        XCTAssertEqual(UsageColumn.cpu.largest(all, gpu: 1, count: 9).map(\.app.name), ["A", "D", "B"], "equals go by memory, and who uses none is left out")
        XCTAssertEqual(UsageColumn.cpu.largest(all, gpu: 1, count: 9, includesIdle: true).map(\.app.name), ["A", "D", "B", "C"])
        XCTAssertEqual(UsageColumn.gpu.largest(all, gpu: 1, count: 9).map(\.app.name), ["B"])
        XCTAssertEqual(UsageColumn.memory.largest(all, gpu: 1, count: 2).map(\.app.name), ["B", "C"])
        XCTAssertEqual(UsageColumn.power.largest(all, gpu: 1, count: 9).map(\.app.name), ["B", "A", "D"])
    }

    func testAShareOfTheGPUIsShownAsLoad() {
        let half = usage("A", gpu: 0.5)
        XCTAssertEqual(UsageColumn.gpu.text(half, gpu: 0.4), Format.percent(0.2))
        XCTAssertEqual(UsageColumn.gpu.text(half, gpu: 0.004), "–", "half of nothing is nothing")
        XCTAssertEqual(UsageColumn.gpu.text(half, gpu: nil), "–")
    }

    func testMemoryUnits() {
        XCTAssertEqual(Format.memory(340 << 20), "340 MB")
        XCTAssertTrue(Format.memory(3 << 30).hasSuffix("GB"))
    }
}
