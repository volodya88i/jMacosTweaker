import Core
import XCTest

@MainActor
private final class FakeApps: RunningApps {
    var bundleIdentifiers: Set<String> = []
    private var changed: (@MainActor () -> Void)?
    func observe(_ change: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        changed = change
        return NSObject()
    }
    func launch(_ identifier: String) {
        bundleIdentifiers.insert(identifier)
        changed?()
    }
}

/// The scenario only asks for an energy mode, and there is no helper here: nothing on the Mac changes.
@MainActor
final class ScenarioAppListTests: XCTestCase {
    /// macOS announces no launch for menu bar apps, so the list itself is watched.
    func testAnAppThatOnlyShowsUpInTheListStartsItsScenario() async {
        let settings = AppSettings(defaults: MemoryDefaults())
        var scenario = Scenario(name: "Recording")
        scenario.when.apps = [ScenarioApp(id: "com.example.menubar", name: "Menu")]
        scenario.then.energy = .lowPower
        settings.stored.scenarios = [scenario]
        let control = ControlModel(settings: settings, store: MonitorStore(readers: HardwareReaders()))
        let tweaks = TweaksModel(control: control, defaults: MemoryDefaults())
        let apps = FakeApps()
        let model = ScenarioModel(settings: settings, control: control, tweaks: tweaks, defaults: MemoryDefaults(), apps: apps)
        model.start()
        XCTAssertEqual(model.active, [])
        apps.launch("com.example.menubar")
        for _ in 0..<500 where model.active.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.active.map(\.name), ["Recording"])
    }
}
