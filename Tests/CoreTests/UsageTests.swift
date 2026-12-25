@testable import Core
import XCTest

final class UsageTests: XCTestCase {
    private let photos = AppIdentity(id: "/System/Applications/Photos.app", name: "Photos")
    private let xcode = AppIdentity(id: "/Applications/Xcode.app", name: "Xcode")

    // MARK: Grouping

    func testHelpersCountForTheirApp() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/F.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        XCTAssertEqual(AppGrouping.identity(path: helper, responsible: nil), AppIdentity(id: "/Applications/Google Chrome.app", name: "Google Chrome"))
        let web = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent"
        let safari = AppGrouping.identity(path: web, responsible: "/System/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari")
        XCTAssertEqual(safari.name, "Safari")
        XCTAssertFalse(safari.isSystem)
        XCTAssertFalse(AppGrouping.isGuest(path: web, of: safari), "WebKit's process says no more than Safari")
    }

    func testToolsAndSystemProcesses() {
        let terminal = AppGrouping.identity(path: "/opt/homebrew/bin/node", responsible: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal")
        XCTAssertEqual(terminal.name, "Terminal")
        XCTAssertFalse(terminal.isSystem)
        XCTAssertTrue(AppGrouping.isGuest(path: "/opt/homebrew/bin/node", of: terminal))
        let alone = AppGrouping.identity(path: "/opt/homebrew/bin/node", responsible: nil)
        XCTAssertEqual(alone, AppIdentity(id: "node", name: "node"))
        XCTAssertTrue(AppGrouping.identity(path: "/usr/libexec/trustd", responsible: nil).isSystem)
        XCTAssertTrue(AppGrouping.identity(path: "/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock", responsible: nil).isSystem)
        XCTAssertFalse(AppGrouping.identity(path: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", responsible: nil).isSystem)
    }

    // MARK: Sums

    private func apps(_ old: [Int32: ProcessCounters], _ new: [Int32: ProcessCounters], gpu: [Int32: Double] = [:], gpuWatts: Double? = nil, owners: [Int32: AppIdentity]) -> [String: AppUsage] {
        let shot = UsageMath.apps(old: old, new: new, gpuTimes: gpu, gpuWatts: gpuWatts, seconds: 10, identity: { owners[$0] }, guest: { _ in nil })
        return Dictionary(uniqueKeysWithValues: shot.apps.map { ($0.app.name, $0) })
    }

    func testEnergyOfAllProcessesOfAnApp() {
        let result = apps(
            [1: ProcessCounters(cpu: 100, energy: 500), 2: ProcessCounters(cpu: 5, energy: 10)],
            [1: ProcessCounters(cpu: 110, energy: 540, memory: 100), 2: ProcessCounters(cpu: 10, energy: 30, memory: 50)],
            owners: [1: xcode, 2: xcode]
        )
        XCTAssertEqual(result["Xcode"]?.watts ?? 0, 6, accuracy: 1e-9)
        XCTAssertEqual(result["Xcode"]?.cpu ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertEqual(result["Xcode"]?.memory, 150)
    }

    func testGPUPowerIsSharedByGPUTime() {
        let same = ProcessCounters(cpu: 1, energy: 1)
        let result = apps([1: same, 2: ProcessCounters(cpu: 0, energy: 0)], [1: same, 2: ProcessCounters(cpu: 1, energy: 10)], gpu: [1: 300, 2: 100], gpuWatts: 20, owners: [1: photos, 2: xcode])
        XCTAssertEqual(result["Photos"]?.watts ?? 0, 15, accuracy: 1e-9)
        XCTAssertEqual(result["Xcode"]?.watts ?? 0, 6, accuracy: 1e-9)
    }

    func testLargestCountsAppsThatRest() {
        let resting = ProcessCounters(cpu: 1, energy: 1, memory: 900)
        let shot = UsageMath.apps(
            old: [1: resting, 2: ProcessCounters(cpu: 1)], new: [1: resting, 2: ProcessCounters(cpu: 9, energy: 5, memory: 100)],
            gpuTimes: [:], gpuWatts: nil, seconds: 10, identity: { [1: photos, 2: xcode][$0] }, guest: { _ in nil }
        )
        XCTAssertEqual(shot.apps.map(\.app), [xcode])
        XCTAssertEqual(shot.largest.map(\.app), [photos, xcode])
        XCTAssertEqual(shot.largest.map(\.memory), [900, 100])
    }

    func testRankingAveragesTheGPUAndKeepsTheLatestMemory() {
        var judge = HeatJudge()
        for (time, share, memory) in [(5.0, 0.2, UInt64(100)), (10, 0.6, 300)] {
            let used = AppUsage(app: photos, watts: 2, cpu: 1, gpuShare: share, memory: memory)
            _ = judge.add(HeatLook(time: time, hottest: 50, usage: AppUsageSnapshot(apps: [used], seconds: 5)))
        }
        XCTAssertEqual(judge.ranking().first?.gpuShare ?? 0, 0.4, accuracy: 1e-9)
        XCTAssertEqual(judge.ranking().first?.memory, 300)
    }

    func testAppsKeepAnIntervalOthersWouldStartOver() {
        var plan = SamplePlan()
        plan.update(demands: [SampleDemand(sources: [.apps, .cpu], interval: 3)], multiplier: 1, now: 0)
        XCTAssertEqual(plan.restart([.apps, .cpu], now: 0), [.apps, .cpu], "nothing to measure from yet")
        XCTAssertEqual(plan.restart([.apps, .cpu], now: 12), [.cpu], "the history looks every 10 s, and must not lose that")
        XCTAssertEqual(plan.restart([.apps, .cpu], now: 50), [.apps, .cpu])
    }

    func testAReusedPIDStartsFromNothing() {
        let result = apps([1: ProcessCounters(started: 1, cpu: 1000, energy: 9000)], [1: ProcessCounters(started: 2, cpu: 2, energy: 5)], owners: [1: xcode])
        XCTAssertEqual(result["Xcode"]?.cpu ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(result["Xcode"]?.watts ?? 0, 0.5, accuracy: 1e-9)
    }

    /// A build starts thousands of compilers that live for a second. Only their parent knows what they used.
    func testCompilersThatEndedBetweenTwoLooksCount() {
        let old: [Int32: ProcessCounters] = [1: ProcessCounters(cpu: 10, childCPU: 100, energy: 20), 7: ProcessCounters(started: 5, parent: 1, cpu: 4, energy: 8)]
        // Process 7 ended after 6 s of CPU time, 4 of which were counted before. Others came and went with 28 s.
        let new: [Int32: ProcessCounters] = [1: ProcessCounters(cpu: 12, childCPU: 134, energy: 24)]
        let result = apps(old, new, owners: [1: xcode, 7: xcode])
        XCTAssertEqual(result["Xcode"]?.cpu ?? 0, (2 + 30) / 10.0, accuracy: 1e-9)
        XCTAssertEqual(result["Xcode"]?.watts ?? 0, (4 + 30 * 2) / 10.0, accuracy: 1e-9)
    }

    func testAWholeFamilyThatEndedIsNotCountedTwice() {
        // The shell (1) ran make (2), which ran a compiler (3). Both were seen for 10 s of work and then ended. The
        // shell's own children time rises by all of it, and only the last second is new.
        let old: [Int32: ProcessCounters] = [1: ProcessCounters(cpu: 1), 2: ProcessCounters(parent: 1, cpu: 2), 3: ProcessCounters(parent: 2, cpu: 8)]
        let result = apps(old, [1: ProcessCounters(cpu: 1, childCPU: 11)], owners: [1: xcode, 2: xcode, 3: xcode])
        XCTAssertEqual(result["Xcode"]?.cpu ?? 0, 0.1, accuracy: 1e-9)
    }

    func testMacsWithoutAnEnergyCounterHaveNoWatts() {
        let result = apps([1: ProcessCounters(cpu: 1)], [1: ProcessCounters(cpu: 6)], owners: [1: xcode])
        XCTAssertNil(result["Xcode"]?.watts)
        XCTAssertEqual(result["Xcode"]?.cpu ?? 0, 0.5, accuracy: 1e-9)
    }

    func testTheReaderSeesThisProcess() throws {
        let reader = AppUsageReader()
        XCTAssertNil(reader.sample())
        var value = 1.0
        let end = Date().addingTimeInterval(0.3)
        while Date() < end { value = (value * 1.000001).truncatingRemainder(dividingBy: 7) }
        let snapshot = try XCTUnwrap(reader.sample())
        XCTAssertGreaterThan(snapshot.apps.reduce(0) { $0 + $1.cpu }, 0.2)
        XCTAssertGreaterThan(value, -1)
    }

    func testCreatorOfAGPUClient() {
        XCTAssertEqual(GPUClients.pid(from: "pid 416, WindowServer"), 416)
        XCTAssertNil(GPUClients.pid(from: "WindowServer"))
    }

    // MARK: The answer

    private struct Scene {
        var judge = HeatJudge()
        var time = 1000.0
        /// Looks every 5 s with the same picture, and returns the last answer.
        mutating func run(_ seconds: Double, at temperature: Double?, _ watts: [(AppIdentity, Double)] = [], cores: [(AppIdentity, Double)] = [], charging: Double? = nil, fans: Double? = nil, forced: Bool = false, total: Double? = nil, throttling: Bool = false) -> HeatAnswer {
            var answer = HeatAnswer(level: .calm, cause: .none)
            for _ in 0..<Int(seconds / 5) {
                time += 5
                let used = watts.map { AppUsage(app: $0.0, watts: $0.1, cpu: $0.1 / 3) } + cores.map { AppUsage(app: $0.0, watts: nil, cpu: $0.1) }
                answer = judge.add(HeatLook(
                    time: time, hottest: temperature, fanShare: fans, fanRPM: fans.map { $0 * 7000 }, usage: AppUsageSnapshot(apps: used, seconds: 5),
                    totalWatts: total, chargingWatts: charging, isThrottling: throttling, fansAreForced: forced
                ))
            }
            return answer
        }
    }

    func testAQuietMacHasNothingToExplain() {
        var scene = Scene()
        let answer = scene.run(60, at: 46, [(photos, 0.3)])
        XCTAssertEqual(answer.level, .calm)
        XCTAssertEqual(answer.cause, .none)
    }

    func testOneAppStandsOut() {
        var scene = Scene()
        let answer = scene.run(240, at: 96, [(photos, 14), (xcode, 2)])
        XCTAssertEqual(answer.level, .hot)
        XCTAssertEqual(answer.cause, .app(photos))
        XCTAssertEqual(answer.watts ?? 0, 14, accuracy: 1e-9)
        XCTAssertEqual(answer.duration, 235, accuracy: 40)
    }

    func testABusyMacIsNotQuietWhileItIsStillCool() {
        var scene = Scene()
        let busy = scene.run(60, at: 60, cores: [(photos, 5)])
        XCTAssertEqual(busy.level, .busy)
        XCTAssertEqual(busy.cause, .app(photos))
        // A little less work does not make the sentence flip.
        XCTAssertEqual(scene.run(70, at: 60, cores: [(photos, 2.6)]).level, .busy)
        let done = scene.run(70, at: 60, cores: [(photos, 0.5)])
        XCTAssertEqual(done.level, .calm)
        XCTAssertEqual(done.cause, .none)
        // Half that work never counts as busy by itself.
        var quiet = Scene()
        XCTAssertEqual(quiet.run(60, at: 60, cores: [(photos, 2.6)]).level, .calm)
    }

    func testAShortSpikeIsNotHot() {
        var scene = Scene()
        XCTAssertEqual(scene.run(15, at: 99, [(photos, 14)]).level, .warm)
        _ = scene.run(40, at: 50, [(photos, 1)])
        XCTAssertEqual(scene.run(60, at: 50, [(photos, 1)]).level, .calm)
    }

    func testNothingIsNamedBeforeEnoughWasSeen() {
        var scene = Scene()
        XCTAssertEqual(scene.run(5, at: 90, [(photos, 14)]).cause, .measuring)
        XCTAssertEqual(scene.run(5, at: 90, [(photos, 14)]).cause, .app(photos))
    }

    func testTwoAppsShareIt() {
        var scene = Scene()
        let others = (0..<8).map { (AppIdentity(id: "tool\($0)", name: "tool\($0)"), 1.2) }
        let answer = scene.run(60, at: 90, [(photos, 7), (xcode, 8)] + others)
        XCTAssertEqual(answer.cause, .apps(xcode, photos))
        XCTAssertEqual(answer.watts ?? 0, 15, accuracy: 1e-9)
    }

    func testNoAppIsBlamedWithoutEvidence() {
        var scene = Scene()
        let many = (0..<20).map { (AppIdentity(id: "tool\($0)", name: "tool\($0)"), 1.0) }
        XCTAssertEqual(scene.run(60, at: 96, many, total: 38), {
            var answer = HeatAnswer(level: .hot, cause: .unclear, watts: 38, hottest: 96)
            answer.duration = 0
            return answer
        }())
        XCTAssertTrue(scene.judge.wantsSystemLook(now: scene.time))
    }

    func testSystemWorkIsNamedOnceItIsSeen() {
        var scene = Scene()
        _ = scene.run(60, at: 90, [(photos, 0.5)])
        XCTAssertTrue(scene.judge.wantsSystemLook(now: scene.time))
        scene.judge.add(system: SystemLoad.parse(" 87.3 mds_stores\n 44.0 mdworker_shared\n  3.1 WindowServer\nbroken\n"), now: scene.time)
        XCTAssertFalse(scene.judge.wantsSystemLook(now: scene.time), "once a minute is enough")
        let answer = scene.run(5, at: 90, [(photos, 0.5)])
        XCTAssertEqual(answer.cause, .system(.indexing))
        XCTAssertEqual(answer.cores ?? 0, 1.313, accuracy: 1e-9)
    }

    func testCalmNeverLooksAtTheSystem() {
        var scene = Scene()
        _ = scene.run(60, at: 60)
        XCTAssertFalse(scene.judge.wantsSystemLook(now: scene.time))
    }

    func testChargingAndForcedFans() {
        var scene = Scene()
        XCTAssertEqual(scene.run(60, at: 74, [(photos, 1)], charging: 62).cause, .charging)
        scene = Scene()
        XCTAssertEqual(scene.run(60, at: 45, [(photos, 1)], fans: 1, forced: true).cause, .fansByChoice)
        scene = Scene()
        XCTAssertEqual(scene.run(60, at: 90, [(photos, 14)], fans: 1, forced: true).cause, .app(photos), "a hot Mac is explained by its heat")
    }

    func testMacsWithoutWattsGoByCores() {
        var scene = Scene()
        let answer = scene.run(60, at: 90, cores: [(photos, 3), (xcode, 0.5)])
        XCTAssertEqual(answer.cause, .app(photos))
        XCTAssertNil(answer.watts)
        XCTAssertEqual(answer.cores ?? 0, 3, accuracy: 1e-9)
    }

    func testALevelDoesNotFlicker() {
        var scene = Scene()
        XCTAssertEqual(scene.run(60, at: 86, [(photos, 9)]).level, .warm)
        XCTAssertEqual(scene.run(120, at: 82, [(photos, 9)]).level, .warm)
        XCTAssertEqual(scene.run(120, at: 78, [(photos, 9)]).level, .busy)
    }

    func testSleepStartsOver() {
        var scene = Scene()
        _ = scene.run(120, at: 96, [(photos, 14)])
        scene.time += 3600
        XCTAssertEqual(scene.run(5, at: 40, [(photos, 14)]), HeatAnswer(level: .calm, cause: .none, hottest: 40))
    }
}
