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
        if arguments.contains("--steady") { Task { await steady(context: context) } }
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
            NSApp.terminate(nil)
        }
    }

    /// Everything is on screen, far outside it, at the same time, so all of it gets its samples in one wait.
    private static func renderAll(context: AppContext, only: Set<String>?, to directory: URL) async {
        var shots: [(window: NSWindow, view: NSView, fits: Bool, url: URL)] = []
        for (name, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            let appearance = NSAppearance(named: name)
            for section in WindowSection.allCases where context.isAvailable(section) && only?.contains(section.rawValue) ?? true {
                // Its own context, because the page on show is part of it.
                let own = AppContext(settings: context.settings, store: context.store, control: context.control, updates: context.updates, tweaks: context.tweaks)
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
        // Pages sample every 2 s and load figures need two samples, so graphs have a few points after this.
        try? await Task.sleep(for: .seconds(12))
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
        NSApp.terminate(nil)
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
            NSApp.terminate(nil)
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
        NSApp.terminate(nil)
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
