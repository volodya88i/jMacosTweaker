import AppKit
import Core
import IOKit.ps
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = AppSettings(defaults: AppDelegate.settingsDefaults)

    /// Debug builds take `--settings-suite <name>` to run against a separate preferences domain, so measurements and
    /// tests never read or write the owner's settings.
    private static var settingsDefaults: UserDefaults {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--settings-suite"), arguments.indices.contains(flag + 1),
           let suite = UserDefaults(suiteName: arguments[flag + 1]) {
            return suite
        }
        #endif
        return .standard
    }

    /// A run with settings of its own keeps its history in memory, unless `--history <file>` names one.
    private static var historyFile: URL? {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--history"), arguments.indices.contains(flag + 1) { return URL(fileURLWithPath: arguments[flag + 1]) }
        if arguments.contains("--settings-suite") { return nil }
        #endif
        return InsightModel.defaultFile
    }

    private lazy var store = MonitorStore(readers: HardwareFactory.makeReaders())
    private lazy var control = ControlModel(settings: settings, store: store)
    private lazy var updates = UpdateChecker(settings: settings, defaults: AppDelegate.settingsDefaults)
    private lazy var tweaks = TweaksModel(control: control, defaults: AppDelegate.settingsDefaults)
    private lazy var scenarios = ScenarioModel(settings: settings, control: control, tweaks: tweaks, defaults: AppDelegate.settingsDefaults)
    private lazy var insight = InsightModel(settings: settings, monitor: store, control: control, historyFile: AppDelegate.historyFile)
    private lazy var context = AppContext(
        settings: settings, store: store, control: control, updates: updates, tweaks: tweaks, scenarios: scenarios, insight: insight
    )
    private lazy var alerts = AlertManager(settings: settings, store: store)
    private let panels = PanelController()
    private var menuBar: MenuBarController?
    private var windows: MainWindowController?
    private var powerSource: CFRunLoopSource?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyAppearance()
        MainMenu.install(pages: WindowSection.inOrder.filter { $0 != .settings && context.isAvailable($0) })
        context.openWindow = { [weak self] section in self?.showWindow(section) }
        context.closePanel = { [weak self] in self?.panels.close() }

        let menuBar = MenuBarController(
            settings: settings,
            store: store,
            onOpen: { [weak self] module, button in self?.openPanel(module, anchor: button) },
            onContextMenu: { [weak self] button in self?.showContextMenu(button) }
        )
        self.menuBar = menuBar
        menuBar.onFitChanged = { [weak self] hidden in self?.context.modulesHiddenByMenuBar = hidden }
        store.onBatch = { [weak self, weak menuBar] batch in
            menuBar?.refresh()
            self?.insight.apply(batch)
            self?.alerts.evaluate()
            self?.control.powerSourceChanged()
        }
        menuBar.settingsChanged()
        alerts.explanation = { [weak self] in self?.insight.explanation }
        alerts.chargeLimit = { [weak self] in self?.control.nativeChargeLimit }
        alerts.settingsChanged()
        updates.settingsChanged()
        // Before the helper is asked for the first time, so the first request is already the scenario's.
        scenarios.start()
        control.start()
        tweaks.efficiency.restart()
        insight.activeScenarios = { [weak self] in self?.scenarios.active.map(\.name) ?? [] }
        insight.settingsChanged()
        insight.didStart()
        LoginItem.registerIfWanted()
        trackSettings()
        installSystemObservers()
        if settings.showsOnboarding {
            showWindow(.dashboard)
        }
        #if DEBUG
        DebugSnapshots.runIfRequested(context: context, settings: settings)
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(context.section)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        control.appBecameActive()
    }

    /// The helper takes care of fans and charging itself. Apps on the efficiency cores would stay there until they quit.
    func applicationWillTerminate(_ notification: Notification) {
        tweaks.efficiency.releaseAll()
    }

    /// An energy mode set by a scenario belongs to macOS and would outlast this app, so quitting waits for it to be put
    /// back, for 3 s at most. If that fails it happens at the next launch. The last minute of the history is written too.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await insight.willQuit()
            if scenarios.mustRestoreEnergy { await scenarios.restoreEnergy() }
            answerTermination()
        }
        // A timer, not a task: it fires even if something blocks the main queue, so quitting can never hang.
        let limit = Timer(timeInterval: 3, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.answerTermination() } }
        RunLoop.main.add(limit, forMode: .common)
        return .terminateLater
    }

    private var terminationAnswered = false

    private func answerTermination() {
        guard !terminationAnswered else { return }
        terminationAnswered = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    /// Re-arms after each change, so settings edits update the menu bar without any polling.
    private func trackSettings() {
        withObservationTracking {
            _ = settings.stored
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.applyAppearance()
                self.menuBar?.settingsChanged()
                self.alerts.settingsChanged()
                self.control.settingsChanged()
                self.updates.settingsChanged()
                self.scenarios.settingsChanged()
                self.insight.settingsChanged()
                self.trackSettings()
            }
        }
    }

    /// Runs after every settings change, so it must not set the same appearance again: that redraws every window.
    private func applyAppearance() {
        let wanted: NSAppearance.Name? = switch settings.stored.appearance {
        case .system: nil
        case .dark, .darker: .darkAqua
        case .light: .aqua
        }
        guard NSApp.appearance?.name != wanted else { return }
        NSApp.appearance = wanted.flatMap(NSAppearance.init(named:))
    }

    private func openPanel(_ module: Module?, anchor: NSStatusBarButton) {
        let context = context
        panels.toggle(module: module, anchor: anchor, solid: context.surfaces != nil) {
            PanelRoot(context: context, module: module)
        }
    }

    private func showWindow(_ section: WindowSection) {
        panels.close()
        context.section = section
        if windows == nil { windows = MainWindowController(context: context) }
        windows?.show()
    }

    private func showContextMenu(_ button: NSStatusBarButton) {
        let menu = NSMenu()
        let open = NSMenuItem(title: String(localized: "Open Gliese"), action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: String(localized: "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        NSMenu.popUpContextMenu(menu, with: NSApp.currentEvent ?? NSEvent(), for: button)
    }

    @objc private func openFromMenu() {
        showWindow(context.section)
    }

    private func installSystemObservers() {
        let engine = store.engine
        let workspace = NSWorkspace.shared.notificationCenter
        func on(_ name: Notification.Name, _ change: @escaping @Sendable (SamplingEngine) async -> Void) {
            let token = workspace.addObserver(forName: name, object: nil, queue: nil) { _ in
                Task { await change(engine) }
            }
            observers.append((workspace, token))
        }
        on(NSWorkspace.willSleepNotification) { await $0.setPaused(true) }
        on(NSWorkspace.didWakeNotification) {
            await $0.setPaused(false)
            await $0.setDisplaysAsleep(false)
        }
        // With only the display off, alerts go on.
        on(NSWorkspace.screensDidSleepNotification) { await $0.setDisplaysAsleep(true) }
        on(NSWorkspace.screensDidWakeNotification) { await $0.setDisplaysAsleep(false) }
        for (name, isSleep) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.didWakeNotification, false)] {
            let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { isSleep ? self?.insight.willSleep() : self?.insight.didWake() }
            }
            observers.append((workspace, token))
        }

        let local = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            let token = local.addObserver(forName: name, object: nil, queue: nil) { _ in
                Task { await engine.setRateMultiplier(Self.rateMultiplier()) }
            }
            observers.append((local, token))
        }
        Task { await engine.setRateMultiplier(Self.rateMultiplier()) }
        installPowerSourceObserver()
    }

    private nonisolated static func rateMultiplier() -> Double {
        let info = ProcessInfo.processInfo
        if info.thermalState == .serious || info.thermalState == .critical { return 3 }
        return info.isLowPowerModeEnabled ? 2 : 1
    }

    /// Power source changes arrive from the OS, so a plug or unplug shows at once without faster polling.
    private func installPowerSourceObserver() {
        // The delegate lives as long as the app.
        guard let source = IOPSNotificationCreateRunLoopSource({ pointer in
            guard let pointer else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(pointer).takeUnretainedValue()
            MainActor.assumeIsolated { delegate.powerSourceChanged() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        powerSource = source
    }

    private func powerSourceChanged() {
        let engine = store.engine
        Task { await engine.expedite(.battery) }
        scenarios.conditionsMayHaveChanged()
    }
}

// MARK: Main menu

extension AppDelegate: MainMenu.Actions, NSMenuItemValidation {
    func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(sender)
    }

    func showSettings(_ sender: Any?) {
        showWindow(.settings)
    }

    func showPage(_ sender: NSMenuItem) {
        guard let page = Self.page(of: sender) else { return }
        showWindow(page)
    }

    func toggleSidebarFromMenu(_ sender: Any?) {
        context.toggleSidebar()
    }

    func openHelp(_ sender: Any?) {
        NSWorkspace.shared.open(ProjectLinks.help)
    }

    func reportIssue(_ sender: Any?) {
        NSWorkspace.shared.open(ProjectLinks.issues)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let page = Self.page(of: menuItem) { menuItem.state = page == context.section ? .on : .off }
        return true
    }

    private static func page(of item: NSMenuItem) -> WindowSection? {
        (item.representedObject as? String).flatMap(WindowSection.init(rawValue:))
    }
}

extension NSApplication {
    /// Quits from inside a task. `terminate` waits in place for `applicationShouldTerminate` to be answered. Started from
    /// a task, that wait would hold the main queue, which is what the answer has to run on.
    func quitFromTask() {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}
