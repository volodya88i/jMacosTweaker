import AppKit
import Core
import Foundation
import Observation

/// Finds out what warms the Mac and keeps the history of it.
///
/// With the history on it takes one look every 10 s, about 0.1% of one core. With it off, only while a view asks.
@MainActor @Observable
final class InsightModel {
    private(set) var answer = HeatAnswer(level: .calm, cause: .none)
    /// Apps by power, averaged over the last 20 s.
    private(set) var apps: [AppUsage] = []
    /// The same and everyone who holds a lot of memory, for lists that can be sorted.
    private(set) var usage: [AppUsage] = []
    private(set) var totalWatts: Double?
    /// False until the first figures per app arrive.
    private(set) var hasUsage = false
    /// Set while the history cannot be written, so the page can say so instead of staying empty.
    private(set) var historyFailed = false
    /// Goes up with every minute written, so an open chart knows when to read again.
    private(set) var recorded = 0

    @ObservationIgnored let store: HistoryStore?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let monitor: MonitorStore
    @ObservationIgnored private let control: ControlModel
    /// Names of the scenarios running now, supplied by whoever knows them.
    @ObservationIgnored var activeScenarios: () -> [String] = { [] }
    @ObservationIgnored private var judge = HeatJudge()
    @ObservationIgnored private var recorder = HistoryRecorder()
    @ObservationIgnored private var lastChange: TimeInterval = -.infinity
    @ObservationIgnored private var lastDemand: [SampleDemand]?
    @ObservationIgnored private var isLookingAtSystem = false
    @ObservationIgnored private var lastCleanup = Date.distantPast
    @ObservationIgnored private var keptDays: Int?
    @ObservationIgnored private var cleaning: Task<Void, Never>?
    @ObservationIgnored private var known: (adapter: Bool?, scenarios: [String]?, fans: String?, protects: Bool) = (nil, nil, nil, false)

    /// Looks closer together than this add nothing, whoever asks for faster sampling.
    private static let interval: TimeInterval = 10
    /// The sentence keeps its subject for this long, so it can be read.
    private static let holdsFor: TimeInterval = 10

    init(settings: AppSettings, monitor: MonitorStore, control: ControlModel, historyFile: URL?) {
        self.settings = settings
        self.monitor = monitor
        self.control = control
        store = try? HistoryStore(url: historyFile)
        historyFailed = store == nil
    }

    static var defaultFile: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("jMacosTweaker/history.sqlite")
    }

    private var keepsHistory: Bool { settings.stored.historyDays > 0 && store != nil }

    func settingsChanged() {
        if keptDays != settings.stored.historyDays {
            let isFirst = keptDays == nil
            keptDays = settings.stored.historyDays
            // A wrong pick, or an imported file, must not cost a month at once. There is time to go back.
            cleaning?.cancel()
            cleaning = Task {
                if !isFirst { try? await Task.sleep(for: .seconds(300)) }
                guard !Task.isCancelled else { return }
                cleaning = nil
                cleanUp(force: true)
            }
        }
        var demand: [SampleDemand] = []
        if keepsHistory {
            demand = [
                SampleDemand(sources: [.apps, .temperatureSummary, .fans, .power], interval: Self.interval),
                SampleDemand(sources: [.battery], interval: 60),
            ]
        }
        guard demand != lastDemand else { return }
        let wasOn = lastDemand?.isEmpty == false
        lastDemand = demand
        let engine = monitor.engine
        // The night is worth knowing about too: a Mac that works with its display off is the one nobody explains.
        Task { await engine.setDemands(owner: "insight", demand, whileDisplaysSleep: true) }
        if demand.isEmpty, wasOn { _ = recorder.flush() }
    }

    func deleteHistory() {
        _ = recorder.flush()
        Task {
            await store?.deleteAll()
            recorded += 1
        }
    }

    // MARK: One look

    func apply(_ batch: SampleBatch) {
        noteChanges()
        // Every look needs a temperature or a figure per app. Batches with neither come far more often.
        guard batch.usage != nil || batch.temperatureSummary != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let flow = monitor.battery.flow
        var charging: Double?
        if case .adapterCharging(_, _, let watts)? = flow { charging = watts }
        let fastest = monitor.fans.current.max { $0.actualRPM < $1.actualRPM }
        let total = flow?.systemWatts
        let look = HeatLook(
            time: now, hottest: monitor.sensors.summary?.hottest,
            fanShare: fastest.map { Self.share($0) }, fanRPM: fastest?.actualRPM, usage: batch.usage, totalWatts: total, chargingWatts: charging,
            isThrottling: [.serious, .critical].contains(ProcessInfo.processInfo.thermalState), fansAreForced: forcedFans != nil
        )
        let next = judge.add(look)
        show(next, now: now)
        if let latest = batch.usage {
            hasUsage = true
            let ranking = judge.ranking()
            let consumers = Array(ranking.filter { ($0.watts ?? $0.cpu) >= 0.05 }.prefix(12))
            if consumers != apps { apps = consumers }
            let busy = Set(ranking.map(\.app))
            let everyone = ranking + latest.largest.filter { !busy.contains($0.app) }
            if everyone != usage { usage = everyone }
        }
        if totalWatts != total { totalWatts = total }
        if judge.wantsSystemLook(now: now) { lookAtSystem() }
        if keepsHistory {
            let battery = monitor.battery.current
            write(recorder.add(look, level: next.level, battery: battery.map { Double($0.percent) / 100 }, onAdapter: battery?.externalConnected, at: Date()))
        }
    }

    /// 0 at a standstill, 1 at the fan's maximum. The slowest speed is already above 0, so a turning fan never looks stopped.
    private static func share(_ fan: FanSnapshot) -> Double {
        guard fan.maximumRPM > 0 else { return 0 }
        return min(max(fan.actualRPM / fan.maximumRPM, 0), 1)
    }

    /// The mode's name while the fans follow the owner or a scenario instead of macOS.
    var forcedFans: String? {
        guard control.helper.status?.fansUnderControl.isEmpty == false else { return nil }
        return settings.stored.fan.preset == .system ? String(localized: "a scenario’s speed") : settings.stored.fan.preset.title
    }

    /// For a notification: only while the Mac is warm and something can be blamed.
    var explanation: (title: String, reason: String)? {
        guard answer.level >= .warm, ![.none, .measuring, .unclear].contains(answer.cause) else { return nil }
        return (HeatText.title(answer, fanMode: forcedFans ?? ""), HeatText.reason(answer, unit: settings.stored.temperatureUnit))
    }

    private func show(_ next: HeatAnswer, now: TimeInterval) {
        let isNews = next.cause != answer.cause || next.level != answer.level
        if isNews, now - lastChange < Self.holdsFor, ![.none, .measuring].contains(answer.cause), next.level <= answer.level {
            // Keep the sentence, but never an old temperature.
            var held = answer
            held.hottest = next.hottest
            held.fanRPM = next.fanRPM
            if held != answer { answer = held }
            return
        }
        if isNews { lastChange = now }
        if next != answer { answer = next }
    }

    private func lookAtSystem() {
        guard !isLookingAtSystem else { return }
        isLookingAtSystem = true
        Task {
            let loads = await Task.detached(priority: .utility) { SystemLoad.look() }.value
            judge.add(system: loads, now: ProcessInfo.processInfo.systemUptime)
            isLookingAtSystem = false
        }
    }

    // MARK: Quitting an app

    /// The running copy of an app the owner could quit, or nil. Never this app, the Finder or a part of macOS.
    static func quittable(_ app: AppIdentity) -> NSRunningApplication? {
        guard app.isApp, !app.isSystem, AppGrouping.fileName(app.id) != "Finder.app", app.id != Bundle.main.bundlePath else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == app.id && $0.activationPolicy != .prohibited }
    }

    // MARK: History

    /// Sleep ends the current minute, so the chart shows a gap instead of a line across the night.
    func willSleep() {
        // The clock the judge reads stands still during sleep, so it would take old looks for fresh ones.
        judge = HeatJudge()
        guard keepsHistory else { return }
        write(recorder.flush())
        note(.sleep)
    }

    func didWake() { note(.wake) }
    func didStart() { note(.started) }

    /// Called while quitting. The last minute may be lost if the app is killed, and nothing else.
    func willQuit() async {
        guard keepsHistory, let store else { return }
        if let minute = recorder.flush() { await store.add(minute) }
        await store.add(HistoryEvent(time: Date(), kind: .stopped))
    }

    private func note(_ kind: HistoryEvent.Kind, _ detail: String? = nil) {
        guard keepsHistory, let store else { return }
        let event = HistoryEvent(time: Date(), kind: kind, detail: detail)
        Task { await store.add(event) }
    }

    /// Writes down what changed since the last batch. The first state seen is where things start, not a change.
    private func noteChanges() {
        if let adapter = monitor.battery.current?.externalConnected {
            if let before = known.adapter, before != adapter { note(adapter ? .adapterConnected : .adapterDisconnected) }
            known.adapter = adapter
        }
        let scenarios = activeScenarios()
        if let before = known.scenarios, before != scenarios {
            for name in scenarios where !before.contains(name) { note(.scenarioStarted, name) }
            for name in before where !scenarios.contains(name) { note(.scenarioEnded, name) }
        }
        known.scenarios = scenarios
        let fans = forcedFans ?? ""
        if let before = known.fans, before != fans { note(.fanMode, fans.isEmpty ? FanPreset.system.title : fans) }
        known.fans = fans
        let protects = control.helper.status?.supervisorReason != nil
        if protects, !known.protects { note(.protection) }
        known.protects = protects
    }

    private func write(_ minute: HistoryMinute?) {
        guard let minute, let store else { return }
        Task {
            await store.add(minute)
            recorded += 1
        }
        cleanUp(force: false)
    }

    /// Forgets what is older than the owner wants, once an hour and whenever the choice changes.
    private func cleanUp(force: Bool) {
        guard let store, cleaning == nil, force || Date().timeIntervalSince(lastCleanup) > 3600 else { return }
        lastCleanup = Date()
        let days = settings.stored.historyDays
        Task {
            if days == 0 { await store.deleteAll() } else { await store.forget(before: Date().addingTimeInterval(-Double(days) * 86400)) }
            recorded += 1
        }
    }
}
