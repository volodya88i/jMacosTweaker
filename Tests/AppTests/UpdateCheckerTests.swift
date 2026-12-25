import Core
import XCTest

/// GitHub's answer, given when the test says so. No request is made.
private actor Answer {
    private var waiting: [CheckedContinuation<LatestRelease?, Never>] = []
    var asked: Int { waiting.count }
    func fetch() async -> LatestRelease? { await withCheckedContinuation { waiting.append($0) } }
    func give(_ release: LatestRelease?) {
        waiting.forEach { $0.resume(returning: release) }
        waiting = []
    }
}

@MainActor
final class UpdateCheckerTests: XCTestCase {
    private let defaults = MemoryDefaults()
    private let answer = Answer()
    private lazy var settings = AppSettings(defaults: MemoryDefaults())

    private func checker() -> UpdateChecker {
        let answer = answer
        return UpdateChecker(settings: settings, defaults: defaults) { await answer.fetch() }
    }

    private func turn(_ on: Bool, _ checker: UpdateChecker) {
        settings.stored.checkForUpdates = on
        checker.settingsChanged()
    }

    private func asked() async {
        for _ in 0..<200 {
            if await answer.asked > 0 { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("GitHub was never asked")
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    func testAFailedCheckIsNotCountedAsDone() async {
        let checker = checker()
        turn(true, checker)
        await asked()
        await answer.give(nil)
        await settle()
        XCTAssertEqual(checker.state, .failed)
        XCTAssertNil(defaults.object(forKey: "updates.lastCheck"), "tried again within the hour")
        turn(false, checker)
    }

    func testOnlyAValidAnswerReadsAsUpToDateAfterARestart() {
        defaults.values["updates.lastCheck"] = Date()   // what a failed check of an older version left
        let checker = checker()
        turn(true, checker)
        XCTAssertEqual(checker.state, .idle)
        turn(false, checker)
    }

    func testAValidAnswerIsSaved() async {
        let checker = checker()
        turn(true, checker)
        await asked()
        await answer.give(LatestRelease(version: ReleaseVersion("0")!))
        await settle()
        guard case .upToDate = checker.state else { return XCTFail("\(checker.state)") }
        XCTAssertNotNil(defaults.object(forKey: "updates.lastCheck"))
        turn(false, checker)
    }

    func testAnAnswerAfterTurningOffIsIgnored() async {
        let checker = checker()
        turn(true, checker)
        await asked()
        turn(false, checker)
        await answer.give(LatestRelease(version: ReleaseVersion("99.0")!))
        await settle()
        XCTAssertEqual(checker.state, .off)
        XCTAssertNil(defaults.string(forKey: "updates.latestVersion"))
        XCTAssertNil(defaults.object(forKey: "updates.lastCheck"))
    }
}
