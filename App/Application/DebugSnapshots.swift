#if DEBUG
import AppKit
import Core
import SwiftUI

/// `--snapshots <dir>` renders every page and panel with live data to PNG, in both appearances, then quits.
/// Debug builds only. It exists because a command-line run cannot capture the screen without a permission grant.
@MainActor
enum DebugSnapshots {
    static func runIfRequested(context: AppContext, settings: AppSettings) {
        let arguments = CommandLine.arguments
        if arguments.contains("--open-window") { context.openWindow(.dashboard) }
        if arguments.contains("--benchmark") { Task { await benchmark(context: context) } }
        if let flag = arguments.firstIndex(of: "--scenarios"), arguments.indices.contains(flag + 1), arguments.contains("--settings-suite") {
            Task { await scenarios(context: context, to: URL(fileURLWithPath: arguments[flag + 1])) }
        }
        if arguments.contains("--steady") { Task { await steady(context: context) } }
        if let flag = arguments.firstIndex(of: "--tour"), arguments.indices.contains(flag + 1) {
            Task { await tour(context: context, stops: arguments[flag + 1].split(separator: ",").map(String.init)) }
        }
        if arguments.contains("--menus") { Task { await menus(context: context) } }
        // `--theme darker` and so on. Saved like any choice, so only for a separate `--settings-suite`.
        if let flag = arguments.firstIndex(of: "--theme"), arguments.indices.contains(flag + 1), arguments.contains("--settings-suite"),
           let choice = AppearanceChoice(rawValue: arguments[flag + 1]) {
            settings.stored.appearance = choice
        }
        if let flag = arguments.firstIndex(of: "--sizes"), arguments.indices.contains(flag + 1) {
            Task { await sizes(context: context, to: URL(fileURLWithPath: arguments[flag + 1])) }
        }
        if let flag = arguments.firstIndex(of: "--sidebar"), arguments.indices.contains(flag + 1) {
            Task { await sidebar(context: context, to: URL(fileURLWithPath: arguments[flag + 1])) }
        }
        if let flag = arguments.firstIndex(of: "--looks"), arguments.indices.contains(flag + 1) {
            Task { await looks(context: context, to: URL(fileURLWithPath: arguments[flag + 1])) }
        }
        guard let flag = arguments.firstIndex(of: "--snapshots"), arguments.indices.contains(flag + 1) else { return }
        let directory = URL(fileURLWithPath: arguments[flag + 1])
        // macOS may serve a cached icon for this bundle identifier; the catalog holds the one this build ships.
        if let icon = NSImage(named: "AppIcon") { NSApp.applicationIconImage = icon }
        if arguments.contains("--accent") { settings.stored.accent = .blue }
        // `--only fans,tweaks` limits the run to some pages and panels.
        var only: Set<String>?
        if let flag = arguments.firstIndex(of: "--only"), arguments.indices.contains(flag + 1) {
            only = Set(arguments[flag + 1].split(separator: ",").map(String.init))
        }
        Task {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            await renderAll(context: context, only: only, to: directory)
            NSApp.quitFromTask()
        }
    }

    /// `--menus` prints every main menu item, whether something answers it, and which page each page item leads to.
    private static func menus(context: AppContext) async {
        try? await Task.sleep(for: .seconds(1))
        for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
            menu.update()
            for item in menu.items where !item.isSeparatorItem {
                let answered = item.action.flatMap { NSApp.target(forAction: $0, to: item.target, from: item) } != nil
                print("\(menu.title) > \(item.title) [\(item.keyEquivalent)] \(answered ? "answered" : "NOTHING ANSWERS") enabled=\(item.isEnabled) state=\(item.state.rawValue)")
                if item.action == #selector(MainMenu.Actions.showPage) {
                    NSApp.sendAction(item.action!, to: nil, from: item)
                    print("   leads to \(context.section.rawValue)")
                }
            }
        }
        NSApp.quitFromTask()
    }

    /// Everything is on screen, far outside it, at the same time, so all of it gets its samples in one wait.
    private static func renderAll(context: AppContext, only: Set<String>?, to directory: URL) async {
        var shots: [(window: NSWindow, view: NSView, fits: Bool, url: URL)] = []
        for (name, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            let appearance = NSAppearance(named: name)
            for section in WindowSection.allCases where context.isAvailable(section) && only?.contains(section.rawValue) ?? true {
                // Its own context, because the page on show is part of it.
                let own = AppContext(settings: context.settings, store: context.store, control: context.control, updates: context.updates, tweaks: context.tweaks, scenarios: context.scenarios, insight: context.insight)
                own.section = section
                let controller = NSHostingController(rootView: RootView(context: own))
                controller.sceneBridgingOptions = [.toolbars]
                controller.sizingOptions = []
                let window = NSWindow(contentViewController: controller)
                window.title = section.title
                window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                window.toolbarStyle = .unified
                // `--tall` shows long pages whole, such as the curve editor at the bottom of Fans.
                window.setContentSize(NSSize(width: 1080, height: CommandLine.arguments.contains("--tall") ? 1500 : 740))
                window.appearance = appearance
                shots.append((window, window.contentView?.superview ?? controller.view, false, directory.appendingPathComponent("\(section.rawValue)-\(suffix).png")))
            }
            // Long pages without the window around them, because a titled window cannot be taller than the screen.
            for (title, page, height) in [
                ("long-tweaks", AnyView(TweaksPage(context: context)), 2700.0), ("long-fans", AnyView(FansPage(context: context)), 1700.0)
            ] where only?.contains(title) ?? false {
                let host = NSHostingView(rootView: page.environment(\.dataTint, context.dataTint).background(Color(nsColor: .windowBackgroundColor)))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = appearance
                shots.append((window, host, false, directory.appendingPathComponent("\(title)-\(suffix).png")))
            }
            for module in Module.allCases + [nil] as [Module?] {
                let title = module?.rawValue ?? "overview"
                guard only?.contains("panel-\(title)") ?? true else { continue }
                let host = NSHostingView(rootView: PanelRoot(context: context, module: module).background(Color(nsColor: .windowBackgroundColor)))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720), styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = host
                window.appearance = appearance
                shots.append((window, host, true, directory.appendingPathComponent("panel-\(title)-\(suffix).png")))
            }
            if only == nil { renderWidgets(to: directory.appendingPathComponent("module-styles-\(suffix).png")) }
        }
        for shot in shots {
            shot.window.isReleasedWhenClosed = false
            shot.window.orderBack(nil)
            shot.window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        }
        // Pages sample every 2 s and load figures need two samples, so graphs have a few points after this. `--wait <seconds>`
        // fills them further.
        let flag = CommandLine.arguments.firstIndex(of: "--wait")
        let wait = flag.flatMap { CommandLine.arguments.indices.contains($0 + 1) ? Double(CommandLine.arguments[$0 + 1]) : nil } ?? 12
        try? await Task.sleep(for: .seconds(wait))
        for shot in shots {
            guard shot.fits else { continue }
            shot.window.setContentSize(shot.view.fittingSize)
            shot.view.layoutSubtreeIfNeeded()
        }
        try? await Task.sleep(for: .milliseconds(300))
        for shot in shots {
            write(shot.view, to: shot.url)
            shot.window.orderOut(nil)
        }
    }

    /// `--benchmark` switches pages in the real window, moved off screen, and reports how long the main thread stayed
    /// blocked after each switch. A background thread pings the main queue every 10 ms; a late reply is a stall.
    private static func benchmark(context: AppContext) async {
        context.openWindow(.dashboard)
        try? await Task.sleep(for: .seconds(2))
        if !CommandLine.arguments.contains("--onscreen") {
            NSApp.windows.first { $0.title == context.section.title }?.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        }
        let monitor = StallMonitor()
        monitor.start()
        try? await Task.sleep(for: .seconds(2))
        for round in 1...3 {
            for section in WindowSection.allCases where context.isAvailable(section) {
                monitor.reset()
                let start = ContinuousClock.now
                context.section = section
                await Task.yield()
                let set = ContinuousClock.now - start
                try? await Task.sleep(for: .milliseconds(1500))
                print(String(format: "round %d %-12@ worst stall %4.0f ms, total stalled %5.0f ms, set %3.0f ms",
                             round, section.rawValue, monitor.worst * 1000, monitor.total * 1000, Double(set.components.attoseconds) / 1e15))
            }
        }
        monitor.stop()
        NSApp.quitFromTask()
    }

    /// `--steady` measures this process's CPU time with the window closed, then on each page for 15 s, on screen.
    /// Run it with `--settings-suite <name>`, so the owner's settings are not touched.
    private static func steady(context: AppContext) async {
        func cpuSeconds() -> Double {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        }
        func measure(_ name: String, seconds: Double = 15) async {
            try? await Task.sleep(for: .seconds(3))
            let start = cpuSeconds()
            try? await Task.sleep(for: .seconds(seconds))
            print(String(format: "steady %-12@ %5.2f%% CPU", name, (cpuSeconds() - start) / seconds * 100))
        }
        try? await Task.sleep(for: .seconds(3))
        // `--steady-only <section>` stays on one page for a minute, for attaching `sample`.
        if let flag = CommandLine.arguments.firstIndex(of: "--steady-only"), CommandLine.arguments.indices.contains(flag + 1),
           let section = WindowSection(rawValue: CommandLine.arguments[flag + 1]) {
            context.openWindow(section)
            await measure(section.rawValue, seconds: 60)
            NSApp.quitFromTask()
            return
        }
        await measure("closed")
        context.openWindow(.dashboard)
        for section in WindowSection.allCases where context.isAvailable(section) {
            context.section = section
            await measure(section.rawValue)
        }
        NSApp.windows.first { $0.title == context.section.title }?.close()
        await measure("reclosed")
        NSApp.quitFromTask()
    }

    /// `--sizes <dir>` puts the real window through a range of widths, from below its minimum to very wide, and reports
    /// what it allows and whether the columns fit. `--only` picks the pages. One picture per page and width.
    private static func sizes(context: AppContext, to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pages = WindowSection.allCases.filter(context.isAvailable)
        if let flag = CommandLine.arguments.firstIndex(of: "--only"), CommandLine.arguments.indices.contains(flag + 1) {
            let only = Set(CommandLine.arguments[flag + 1].split(separator: ",").map(String.init))
            pages = pages.filter { only.contains($0.rawValue) }
        }
        setlinebuf(stdout)
        var widths = [500.0, 760, 900, 1000, 1280, 1500]
        if let flag = CommandLine.arguments.firstIndex(of: "--widths"), CommandLine.arguments.indices.contains(flag + 1) {
            widths = CommandLine.arguments[flag + 1].split(separator: ",").compactMap { Double($0) }
        }
        func columns(_ view: NSView) -> [NSRect] {
            if let split = view as? NSSplitView { return split.arrangedSubviews.map { $0.convert($0.bounds, to: nil) } }
            return view.subviews.lazy.map(columns).first { !$0.isEmpty } ?? []
        }
        context.openWindow(pages.first ?? .dashboard)
        guard let window = NSApp.windows.first(where: { $0.title == context.section.title }) else { return }
        try? await Task.sleep(for: .seconds(6))
        for page in pages {
            context.section = page
            for width in widths {
                let asked = NSRect(x: 40, y: 80, width: width, height: 760)
                let allowed = NSSize(width: max(asked.width, window.minSize.width), height: max(asked.height, window.minSize.height))
                window.setFrame(NSRect(origin: asked.origin, size: allowed), display: true)
                try? await Task.sleep(for: .milliseconds(700))
                let parts = columns(window.contentView?.superview ?? NSView()).map { "\(Int($0.minX))…\(Int($0.maxX))" }
                print("\(page.rawValue) asked \(Int(width)) got \(Int(window.frame.width)) min \(Int(window.minSize.width)) columns \(parts)")
                let url = directory.appendingPathComponent("\(page.rawValue)-\(Int(width)).png")
                if CommandLine.arguments.contains("--live") {
                    // As the screen shows it, with glass and materials, and only this window. Needs the permission.
                    await capture(window, to: url)
                } else if let view = window.contentView?.superview {
                    write(view, to: url)
                }
            }
        }
        NSApp.quitFromTask()
    }

    /// `--looks <dir>` switches the open window through every appearance, as the picker does, and opens the overview
    /// popover in each. Captured from the screen. Needs a separate `--settings-suite`, because it changes the setting.
    private static func looks(context: AppContext, to directory: URL) async {
        guard CommandLine.arguments.contains("--settings-suite") else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        context.openWindow(.dashboard)
        guard let window = NSApp.windows.first(where: { $0.title == context.section.title }), let anchor = window.contentView else { return }
        window.setFrame(NSRect(x: 40, y: 80, width: 900, height: 760), display: true)
        try? await Task.sleep(for: .seconds(5))
        for choice in AppearanceChoice.allCases {
            context.settings.stored.appearance = choice
            try? await Task.sleep(for: .seconds(1))
            await capture(window, to: directory.appendingPathComponent("\(choice.rawValue)-window.png"))
            let panels = PanelController()
            panels.toggle(module: nil, anchor: anchor, solid: context.surfaces != nil) { PanelRoot(context: context, module: nil) }
            try? await Task.sleep(for: .seconds(1.5))
            if let popover = window.childWindows?.last {
                await capture(popover, to: directory.appendingPathComponent("\(choice.rawValue)-popover.png"))
            }
            panels.close()
            try? await Task.sleep(for: .milliseconds(400))
        }
        NSApp.quitFromTask()
    }

    /// `--scenarios <dir>` shows the scenarios of the settings suite at work: the page, the editor of each, and the pages
    /// whose settings one decides. Then changes the fan mode by hand, which has to win. Run it with `--preview-controls`.
    private static func scenarios(context: AppContext, to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setlinebuf(stdout)
        context.openWindow(.scenarios)
        guard let window = NSApp.windows.first(where: { $0.title == context.section.title }) else { return }
        window.setFrame(NSRect(x: 40, y: 80, width: 900, height: 760), display: true)
        try? await Task.sleep(for: .seconds(4))
        func report(_ step: String) {
            let outcome = context.scenarios.outcome
            let fan = context.control.buildFanRequest().policies[0]
            print("\(step): active \(context.scenarios.active.map(\.name)), awake \(context.scenarios.awake.session != nil), energy \(String(describing: outcome.energy?.value)), fans \(String(describing: fan)), own mode \(context.settings.stored.fan.preset)")
        }
        report("start")
        await capture(window, to: directory.appendingPathComponent("page.png"))
        for (index, scenario) in context.settings.stored.scenarios.enumerated() {
            NotificationCenter.default.post(name: ScenariosPage.editForDebugging, object: scenario.id)
            try? await Task.sleep(for: .seconds(1.2))
            if let sheet = window.attachedSheet {
                await capture(sheet, to: directory.appendingPathComponent("editor-\(index).png"))
            }
            NotificationCenter.default.post(name: ScenariosPage.editForDebugging, object: nil)
            try? await Task.sleep(for: .seconds(0.8))
        }
        for section in [WindowSection.dashboard, .fans, .tweaks] {
            context.section = section
            try? await Task.sleep(for: .seconds(1))
            await capture(window, to: directory.appendingPathComponent("\(section.rawValue).png"))
        }
        let panels = PanelController()
        if let anchor = window.contentView {
            panels.toggle(module: .fans, anchor: anchor, solid: context.surfaces != nil) { PanelRoot(context: context, module: .fans) }
            try? await Task.sleep(for: .seconds(1.5))
            if let popover = window.childWindows?.last { await capture(popover, to: directory.appendingPathComponent("popover.png")) }
            panels.close()
        }
        context.control.select(preset: .custom)
        report("fan mode chosen by hand")
        context.scenarios.takeOver(.awake)
        report("awake ended by hand")
        let all = context.settings.stored.scenarios
        context.settings.stored.scenarios = []
        try? await Task.sleep(for: .milliseconds(200))
        report("scenarios deleted")
        context.settings.stored.scenarios = all
        try? await Task.sleep(for: .milliseconds(200))
        report("scenarios back")
        NSApp.quitFromTask()
    }

    /// `--tour <page,page,…>` opens one page after the other, as clicks in the sidebar do, and reports how evenly the
    /// frames came. `down` scrolls the page on show, and the name of a fan mode selects it. Slow enough to film the window meanwhile.
    private static func tour(context: AppContext, stops: [String]) async {
        setlinebuf(stdout)
        guard let first = stops.first.flatMap(WindowSection.init) else { return }
        func scroller(_ view: NSView) -> NSScrollView? {
            if let found = view as? NSScrollView, found.frame.width > 450 { return found }
            return view.subviews.lazy.compactMap(scroller).first
        }
        context.openWindow(first)
        guard let window = NSApp.windows.first(where: { $0.title == context.section.title }) else { return }
        window.setFrame(NSRect(x: 40, y: 80, width: 900, height: 760), display: true)
        try? await Task.sleep(for: .seconds(6))
        let meter = FrameMeter()
        for stop in stops.dropFirst() {
            meter.start(in: window)
            if let page = WindowSection(rawValue: stop) {
                context.section = page
            } else if let preset = FanPreset(rawValue: stop) {
                context.control.select(preset: preset)
            } else if let view = window.contentView.flatMap(scroller) {
                view.contentView.scroll(to: NSPoint(x: 0, y: view.contentView.bounds.minY + 160))
                view.reflectScrolledClipView(view.contentView)
            }
            try? await Task.sleep(for: .milliseconds(700))
            print("to \(stop): \(meter.stop())")
            try? await Task.sleep(for: .milliseconds(500))
        }
        NSApp.quitFromTask()
    }

    /// `--sidebar <dir>` hides and shows the sidebar at several widths. Reports how evenly the frames came and takes
    /// pictures on the way.
    private static func sidebar(context: AppContext, to directory: URL) async {
        setlinebuf(stdout)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var pages: [WindowSection] = [.dashboard, .fans, .settings]
        if let flag = CommandLine.arguments.firstIndex(of: "--only"), CommandLine.arguments.indices.contains(flag + 1) {
            pages = CommandLine.arguments[flag + 1].split(separator: ",").compactMap { WindowSection(rawValue: String($0)) }
        }
        var widths = [500.0, 800, 1080]
        if let flag = CommandLine.arguments.firstIndex(of: "--widths"), CommandLine.arguments.indices.contains(flag + 1) {
            widths = CommandLine.arguments[flag + 1].split(separator: ",").compactMap { Double($0) }
        }
        context.openWindow(pages[0])
        guard let window = NSApp.windows.first(where: { $0.title == context.section.title }) else { return }
        try? await Task.sleep(for: .seconds(5))
        // The button in the title bar, pressed the way a mouse does it.
        let before = context.sidebar.isVisible
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let point = NSPoint(x: 110, y: window.frame.height - 25)
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        try? await Task.sleep(for: .seconds(1))
        print("click on the sidebar button: \(context.sidebar.isVisible != before ? "works" : "does nothing")")
        let meter = FrameMeter()
        for page in pages {
            context.section = page
            for width in widths {
                window.setFrame(NSRect(x: 40, y: 80, width: width, height: 760), display: true)
                try? await Task.sleep(for: .seconds(1))
                for step in ["1", "2"] {
                    meter.start(in: window)
                    context.toggleSidebar()
                    if CommandLine.arguments.contains("--live") {
                        for shot in 0..<4 { await capture(window, to: directory.appendingPathComponent("\(page.rawValue)-\(Int(width))-\(step)-\(shot).png")) }
                    }
                    try? await Task.sleep(for: .milliseconds(700))
                    print("\(page.rawValue) \(Int(width)) toggle \(step): visible \(context.sidebar.isVisible), window \(Int(window.frame.width)), \(meter.stop())")
                }
            }
        }
        NSApp.quitFromTask()
    }

    /// One window as the screen shows it. Needs the screen recording permission.
    private static func capture(_ window: NSWindow, to url: URL) async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", url.path]
        try? process.run()
        while process.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private static func renderWidgets(to url: URL) {
        let history: [Float] = [8, 9, 12, 18, 30, 26, 14, 11, 16, 22, 19, 12]
        var entries: [WidgetView.Entry] = []
        for (module, value, fraction) in [(Module.cpu, "11%", 0.11), (.memory, "70%", 0.7), (.gpu, "22%", 0.22), (.temperature, "42°", 0.42), (.fans, "2,380", 0.3), (.battery, "62%", 0.62), (.power, "18 W", nil)] as [(Module, String, Double?)] {
            for style in module.allowedStyles {
                entries.append(.init(content: WidgetContent(module: module, value: value, fraction: fraction), style: style, showsLabel: true, history: history))
            }
        }
        entries.append(.init(content: WidgetContent(module: .temperature, value: "96°", fraction: 0.96, level: .critical), style: .sparkline, showsLabel: true, history: history))
        let rows = stride(from: 0, to: entries.count, by: 8).map { Array(entries[$0..<min($0 + 8, entries.count)]) }
        let stack = NSView(frame: NSRect(x: 0, y: 0, width: 620, height: rows.count * 28))
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        for (index, row) in rows.enumerated() {
            let view = WidgetView(frame: NSRect(x: 0, y: (rows.count - index - 1) * 28, width: 620, height: 24))
            view.entries = row
            stack.addSubview(view)
        }
        write(stack, to: url)
    }

    private static func write(_ view: NSView, to url: URL) {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Times the display's frames as the main thread gets them, and follows the left edge of the page.
@MainActor
final class FrameMeter: NSObject {
    private var link: CADisplayLink?
    private var times: [CFTimeInterval] = []
    private var edges: [Int] = []
    private weak var window: NSWindow?

    func start(in window: NSWindow) {
        self.window = window
        times = []
        edges = []
        link = window.contentView?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        times.append(link.timestamp)
        func split(_ view: NSView) -> NSSplitView? {
            (view as? NSSplitView) ?? view.subviews.lazy.compactMap(split).first
        }
        if let page = window?.contentView.flatMap(split)?.arrangedSubviews.last {
            edges.append(Int(page.convert(page.bounds, to: nil).minX))
        }
    }

    func stop() -> String {
        link?.invalidate()
        let gaps = zip(times.dropFirst(), times).map { ($0 - $1) * 1000 }
        let late = gaps.filter { $0 > 12.5 }.count
        let worst = gaps.indices.max { gaps[$0] < gaps[$1] }.map { (times[$0] - times[0]) * 1000 } ?? 0
        return String(format: "%d frames, worst gap %.0f ms at %.0f ms, %d over 12 ms, edge ", gaps.count, gaps.max() ?? 0, worst, late)
            + edges.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }.map(String.init).joined(separator: " ")
    }
}

/// Measures how late the main queue answers. Debug builds only.
final class StallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var running = false
    private var worstValue = 0.0
    private var totalValue = 0.0

    var worst: Double { lock.withLock { worstValue } }
    var total: Double { lock.withLock { totalValue } }

    func reset() { lock.withLock { worstValue = 0; totalValue = 0 } }

    func start() {
        lock.withLock { running = true }
        Thread.detachNewThread { [self] in
            while lock.withLock({ running }) {
                let sent = ProcessInfo.processInfo.systemUptime
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let late = ProcessInfo.processInfo.systemUptime - sent
                if late > 0.016 { lock.withLock { worstValue = max(worstValue, late); totalValue += late } }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    func stop() { lock.withLock { running = false } }
}
#endif
