import Core
import XCTest

/// No power assertion is taken and no process is touched: both are replaced.
@MainActor
final class AwakeAndEfficiencyTests: XCTestCase {
    func testARefusedKeepAwakeSaysSo() {
        let awake = KeepAwake(take: { _, _ in nil })
        awake.start(for: nil, keepsDisplayOn: false)
        XCTAssertNil(awake.session)
        XCTAssertNotNil(awake.error)
        awake.stop()
        XCTAssertNil(awake.error)
    }

    private let app = EfficiencyModel.App(path: "/Apps/Example.app", name: "Example")

    private func placement(refusing refused: Set<pid_t>) async -> EfficiencyModel.Placement? {
        let path = app.path
        let model = EfficiencyModel(defaults: MemoryDefaults(), find: { _ in [path: [1, 2]] }, move: { _, pid in !refused.contains(pid) })
        model.add(app)
        for _ in 0..<100 where model.placements[path] == nil { try? await Task.sleep(for: .milliseconds(10)) }
        let result = model.placements[path]
        model.releaseAll()
        return result
    }

    func testThePageDoesNotClaimWhatCouldNotBeMoved() async {
        let all = await placement(refusing: [])
        let some = await placement(refusing: [2])
        let none = await placement(refusing: [1, 2])
        XCTAssertEqual(all, .confined)
        XCTAssertEqual(some, .partly)
        XCTAssertEqual(none, .refused)
    }
}
