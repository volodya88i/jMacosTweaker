import AppKit
import Core

/// Where macOS remembers status items that were Command-dragged. macOS forgets a position when an item is removed, and a
/// remembered one counts for more than the order in which items are made.
struct StatusItemPositions {
    let defaults: UserDefaults
    private static let orderKey = "menubar.order"

    static func key(_ name: String) -> String { "NSStatusItem Preferred Position jmt.\(name)" }

    /// Runs `remove` and puts the positions of these items back.
    func keeping(_ names: [String], during remove: () -> Void) {
        let saved = names.map { (Self.key($0), defaults.object(forKey: Self.key($0))) }
        remove()
        for (key, value) in saved where value != nil { defaults.set(value, forKey: key) }
    }

    /// For several items. An order changed in the app wins over the remembered places.
    func orderWillBeUsed(_ order: [String]) {
        let previous = defaults.object(forKey: Self.orderKey) as? [String] ?? []
        if previous.filter(order.contains) != order.filter(previous.contains) {
            for name in order { defaults.removeObject(forKey: Self.key(name)) }
        }
        defaults.set(order, forKey: Self.orderKey)
    }
}

/// Owns the status items. Each enabled module is an independent item with its own demand; a disabled module has no
/// item and causes no polling. A plain app icon appears whenever nothing else would be visible.
@MainActor
final class MenuBarController: NSObject {
    @MainActor private final class Slot {
        let item: NSStatusItem
        let view = WidgetView()
        init(item: NSStatusItem) { self.item = item }
    }

    private static let fallbackKey = "fallback"
    private static let combinedKey = "combined"

    private let settings: AppSettings
    private let store: MonitorStore
    private let onOpen: (Module?, NSStatusBarButton) -> Void
    private let onContextMenu: (NSStatusBarButton) -> Void

    private var slots: [String: Slot] = [:]
    private var visible: Set<Module> = []
    /// When each visible module appeared, and under which rule. A changed rule starts over.
    private var appeared: [Module: (at: TimeInterval, rule: VisibilityRule)] = [:]
    private let positions = StatusItemPositions(defaults: .standard)
    private var fitCheck: Task<Void, Never>?
    private var lastDemands: [SampleDemand] = []
    private var layout: [String] = []
    private var demandSync: Task<Void, Never>?
    /// Reports modules macOS could not fit, for example beside the notch.
    var onFitChanged: (([Module]) -> Void)?

    init(
        settings: AppSettings,
        store: MonitorStore,
        onOpen: @escaping (Module?, NSStatusBarButton) -> Void,
        onContextMenu: @escaping (NSStatusBarButton) -> Void
    ) {
        self.settings = settings
        self.store = store
        self.onOpen = onOpen
        self.onContextMenu = onContextMenu
        super.init()
        // macOS 27 draws the menu bar itself, and an item's window no longer says whether it can be seen.
        if #unavailable(macOS 27) {
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(occlusionChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            center.addObserver(self, selector: #selector(scheduleFitCheck), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
    }

    private var enabledWidgets: [WidgetConfig] {
        settings.stored.widgets.filter { $0.enabled && store.availability.isAvailable($0.module) }
    }

    /// Call after any settings change.
    func settingsChanged() {
        updateDemands()
        rebuild()
        refresh()
    }

    /// Call after each sample batch.
    func refresh() {
        // A pinned sensor may need a lighter read once the sensor list is known. No change means no work here.
        updateDemands()
        // Each module's content is worked out once per batch and shared by the visibility check and the drawing.
        let unit = settings.stored.temperatureUnit
        let enabled = enabledWidgets
        var contents: [Module: WidgetContent] = [:]
        for config in enabled { contents[config.module] = WidgetEvaluator.content(for: config, store: store, unit: unit) }
        let visibleNow = computeVisibility(enabled, contents)
        if visibleNow != visible {
            visible = visibleNow
            rebuild()
        }
        update(enabled, contents)
    }

    private func computeVisibility(_ enabled: [WidgetConfig], _ contents: [Module: WidgetContent]) -> Set<Module> {
        var result = Set<Module>()
        let now = ProcessInfo.processInfo.systemUptime
        for config in enabled {
            guard let content = contents[config.module] else { continue }
            let since = appeared[config.module].flatMap { $0.rule == config.visibility ? $0.at : nil }
            if WidgetEvaluator.isVisible(
                rule: config.visibility, module: config.module, raw: content.rawValue, battery: store.battery.current,
                wasVisible: visible.contains(config.module), onScreenFor: since.map { now - $0 }
            ) {
                result.insert(config.module)
                if since == nil { appeared[config.module] = (now, config.visibility) }
            } else {
                appeared[config.module] = nil
            }
        }
        return result
    }

    private func demand(for config: WidgetConfig) -> SampleDemand {
        var sources = config.module.sources
        // A pinned sensor outside the summary groups needs the full read.
        if config.module == .temperature, let pinned = config.pinnedSensor, !store.sensors.isInSummary(pinned) { sources = [.temperatureFull] }
        // Rules on battery state need battery data even for another module.
        switch config.visibility {
        case .whileCharging, .onBattery: sources.insert(.battery)
        default: break
        }
        return SampleDemand(sources: sources, interval: config.interval)
    }

    private func updateDemands() {
        let wanted = enabledWidgets.map(demand)
        guard wanted != lastDemands else { return }
        lastDemands = wanted
        let engine = store.engine
        let previous = demandSync
        // Chained, so rapid toggles reach the engine in order.
        demandSync = Task {
            await previous?.value
            await engine.setDemands(owner: "widgets", wanted)
        }
    }

    /// Recreates items in order. New items appear to the left, so they are created from last to first.
    private func rebuild() {
        let shown = enabledWidgets.filter { visible.contains($0.module) }
        // Items are only recreated when the set or order changes. Anything else updates them in place, so changing a
        // setting does not make the menu bar flicker.
        let wanted = settings.stored.combined && !shown.isEmpty ? [Self.combinedKey] : shown.map(\.module.rawValue)
        guard wanted != layout || slots.isEmpty else { return }
        layout = wanted

        positions.keeping(Module.allCases.map(\.rawValue) + [Self.combinedKey, Self.fallbackKey]) {
            for slot in slots.values { NSStatusBar.system.removeStatusItem(slot.item) }
        }
        slots.removeAll()
        if !settings.stored.combined { positions.orderWillBeUsed(settings.stored.widgets.map(\.module.rawValue)) }

        if shown.isEmpty {
            addSlot(key: Self.fallbackKey, module: nil)
        } else if settings.stored.combined {
            addSlot(key: Self.combinedKey, module: nil)
        } else {
            for config in shown.reversed() { addSlot(key: config.module.rawValue, module: config.module) }
        }
        scheduleFitCheck()
    }

    private func addSlot(key: String, module: Module?) {
        let autosaveName = "jmt.\(key)"
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = autosaveName
        let slot = Slot(item: item)
        slots[key] = slot
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(clicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.identifier = NSUserInterfaceItemIdentifier(key)
        if key == Self.fallbackKey {
            item.length = NSStatusItem.squareLength
            button.image = NSImage(systemSymbolName: "gauge.with.dots.needle.33percent", accessibilityDescription: "Gliese")
            return
        }
        slot.view.frame = button.bounds
        slot.view.autoresizingMask = [.width, .height]
        button.addSubview(slot.view)
        button.setAccessibilityLabel(module?.title ?? "Gliese")
    }

    private func entry(_ config: WidgetConfig, _ contents: [Module: WidgetContent]) -> WidgetView.Entry {
        let content = contents[config.module] ?? WidgetEvaluator.content(for: config, store: store, unit: settings.stored.temperatureUnit)
        return WidgetView.Entry(
            content: content,
            style: config.style,
            showsLabel: config.showsLabel,
            history: config.style == .sparkline ? WidgetEvaluator.recentHistory(config.module, store: store) : []
        )
    }

    private func update(_ enabled: [WidgetConfig], _ contents: [Module: WidgetContent]) {
        let accent = Tokens.menuBarAccent(settings.stored.accent)
        let shown = enabled.filter { visible.contains($0.module) }
        if settings.stored.combined, let slot = slots[Self.combinedKey] {
            apply(shown.map { entry($0, contents) }, to: slot, accent: accent)
            slot.item.button?.setAccessibilityValue(Self.accessibilityValue(slot.view.entries))
        }
        for config in shown {
            if let slot = slots[config.module.rawValue] {
                apply([entry(config, contents)], to: slot, accent: accent)
                slot.item.button?.setAccessibilityValue(Self.accessibilityValue(slot.view.entries))
            }
        }
    }

    private func apply(_ entries: [WidgetView.Entry], to slot: Slot, accent: NSColor) {
        slot.view.accent = accent
        guard slot.view.entries != entries else { return }
        slot.view.entries = entries
        let width = slot.view.requiredWidth()
        if slot.item.length != width { slot.item.length = width }
    }

    static func accessibilityValue(_ entries: [WidgetView.Entry]) -> String {
        guard entries.count > 1 else { return entries.first?.content.value ?? "" }
        return entries.map { "\($0.content.module.title) \($0.content.value)" }.joined(separator: ", ")
    }

    /// The modules of items macOS reports as covered. All of several at once means a hidden menu bar, as in full screen.
    static func unfit(_ items: [(modules: [Module], visible: Bool)]) -> [Module] {
        if items.count > 1, items.allSatisfy({ !$0.visible }) { return [] }
        let hidden = items.filter { !$0.visible }.flatMap(\.modules)
        return Module.allCases.filter(hidden.contains)
    }

    @objc private func occlusionChanged(_ notification: Notification) {
        guard slots.values.contains(where: { $0.item.button?.window === notification.object as? NSWindow }) else { return }
        scheduleFitCheck()
    }

    /// Items that do not fit report their windows as occluded. Looked at a moment later, once they have settled.
    @objc private func scheduleFitCheck() {
        if #available(macOS 27, *) { return }
        fitCheck?.cancel()
        fitCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.checkFit()
        }
    }

    private func checkFit() {
        onFitChanged?(Self.unfit(slots.compactMap { key, slot in
            guard key != Self.fallbackKey, let window = slot.item.button?.window else { return nil }
            return (slot.view.entries.map(\.content.module), window.occlusionState.contains(.visible))
        }))
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            onContextMenu(sender)
            return
        }
        onOpen(sender.identifier.flatMap { Module(rawValue: $0.rawValue) }, sender)
    }
}
