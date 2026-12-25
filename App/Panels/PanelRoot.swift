import AppKit
import Core
import SwiftUI

/// Content of the popover under a status item: one module's detail, or the overview for the combined item.
struct PanelRoot: View {
    let context: AppContext
    let module: Module?

    private var store: MonitorStore { context.store }

    private var sources: Set<SampleSource> {
        switch module {
        case .cpu: [.cpu, .frequency]
        case .memory: [.memory]
        case .gpu: [.gpu, .frequency]
        case .temperature: [.temperatureSummary]
        case .fans: [.fans, .temperatureSummary]
        case .battery, .power: [.battery, .power]
        case .network: [.network]
        case .disk: [.disk]
        case nil:
            [.cpu, .memory, .gpu, .temperatureSummary, .fans, .battery, .power]
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            PanelHeader(context: context, module: module, section: section)
            Cascade(distance: 8) { content }
            PanelFooter(context: context, controlsHardware: module == nil || [.fans, .battery, .power].contains(module))
        }
        .padding(14)
        .frame(width: Tokens.Size.panelWidth)
        // The popover takes its height from this content; without this, cards would stretch to fill a guessed height.
        .fixedSize(horizontal: false, vertical: true)
        .pageSurface()
        .environment(\.dataTint, context.dataTint)
        .environment(\.surfaces, context.surfaces)
        .stillText()
        .sampling(sources, engine: store.engine)
        .sampling([.apps], every: 3, engine: store.engine)
        .task { await context.control.refresh() }
    }

    private var section: WindowSection {
        switch module {
        case .cpu, .memory, .gpu, .network, .disk: .performance
        case .temperature: .sensors
        case .fans: .fans
        // A desktop Mac has a power figure, but no page about its battery.
        case .battery, .power: store.availability.hasBattery ? .battery : .dashboard
        case nil: .dashboard
        }
    }

    @ViewBuilder private var content: some View {
        switch module {
        case .cpu:
            Card { CPUDetail(model: store.cpu, frequency: store.frequency, compact: true) }
            AppRanking(context: context, column: .cpu)
        case .memory:
            Card { MemoryDetail(model: store.memory, compact: true) }
            AppRanking(context: context, column: .memory)
        case .network:
            Card { ThroughputDetail(kind: .network, model: store.network, compact: true) }
        case .disk:
            Card { ThroughputDetail(kind: .disk, model: store.disk, compact: true) }
        case .gpu:
            Card { GPUDetail(model: store.gpu, frequency: store.frequency, compact: true) }
            AppRanking(context: context, column: .gpu)
        case .temperature:
            Card {
                TemperatureChart(context: context)
                Divider()
                TemperatureRows(context: context)
            }
        case .fans:
            FansCard(context: context)
        case .battery:
            PanelBatteryCard(context: context)
            ChargePauseCard(context: context, compact: true)
        case .power:
            PanelPowerCard(context: context)
            PowerRanking(context: context, count: 6)
        case nil:
            if store.availability.hasFans { FansCard(context: context) }
            if store.availability.hasBattery { ChargePauseCard(context: context, compact: true) }
            LoadGrid(context: context)
            Card {
                CardHeader(symbol: "thermometer.medium", title: String(localized: "Temperature"), tint: Module.temperature.tint)
                TemperatureChart(context: context, height: 56)
            }
            PowerRanking(context: context)
        }
    }
}

/// How the Mac is and why, the same sentence as in the window. The buttons open the window.
private struct PanelHeader: View {
    let context: AppContext
    let module: Module?
    let section: WindowSection

    var body: some View {
        let answer = context.insight.answer
        let text = AnswerText(context: context)
        HStack(spacing: 10) {
            HeatArc(celsius: answer.hottest, level: answer.level, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(text.title).font(.headline).lineLimit(2)
                Text(text.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            .fixedSize(horizontal: false, vertical: true)
            .motion(Motion.layout, value: text.title)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button {
                context.openWindow(section)
            } label: {
                Image(systemName: "macwindow")
            }
            .help(String(localized: "Open Gliese"))
            .accessibilityLabel(String(localized: "Open Gliese"))
            .glassIconButton()
            Button {
                context.openWindow(.settings)
            } label: {
                Image(systemName: "gearshape")
            }
            .help(String(localized: "Settings"))
            .accessibilityLabel(String(localized: "Settings"))
            .glassIconButton()
        }
    }
}

private struct PanelFooter: View {
    let context: AppContext
    /// Only where something on show can be handed back.
    let controlsHardware: Bool

    var body: some View {
        HStack {
            if controlsHardware, context.control.helper.state == .running {
                Button {
                    context.control.restoreDefaults()
                } label: {
                    Label(String(localized: "Restore Defaults"), systemImage: "arrow.uturn.backward")
                }
                .help(String(localized: "Returns fans and charging to system control"))
            }
            Spacer()
            let keepAwake = context.tweaks.keepAwake
            if keepAwake.session == nil, let scenario = context.scenarios.name(for: .awake) {
                Button {
                    context.scenarios.takeOver(.awake)
                } label: {
                    Label(String(localized: "Awake"), systemImage: "cup.and.saucer.fill").foregroundStyle(.orange)
                }
                .help(String(localized: "Awake through the scenario \(scenario). Click to let the Mac sleep."))
            } else if keepAwake.session != nil {
                Button {
                    keepAwake.stop()
                } label: {
                    Label(String(localized: "Awake"), systemImage: "cup.and.saucer.fill").foregroundStyle(.orange)
                }
                .help(keepAwake.status + " " + String(localized: "Click to let the Mac sleep."))
            } else {
                if let error = keepAwake.error {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(error).accessibilityLabel(error)
                }
                KeepAwakeMenu(keepAwake: keepAwake)
            }
            Button {
                NSApp.terminate(nil)
            } label: {
                Label(String(localized: "Quit"), systemImage: "power")
            }
            .help(String(localized: "Quit Gliese"))
        }
        .controlSize(.small)
        .glassButton()
    }
}

/// Fans, their mode, and what a curve is following right now.
private struct FansCard: View {
    let context: AppContext

    var body: some View {
        let control = context.control
        Card(padding: 12) {
            FansGrid(context: context, compact: true)
            if control.fanBlockReason == nil {
                ScenarioNote(model: context.scenarios, setting: .fans)
                FanPresetPicker(control: control, presets: [.system, .constant, .custom])
                    .frame(maxWidth: .infinity)
                switch control.mode(of: nil) {
                case .constant:
                    FixedSpeedRow(context: context)
                case .custom:
                    CustomCurveRow(context: context, followLine: followLine)
                case nil:
                    Text([String(localized: "Fans are set separately"), followLine].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                default:
                    EmptyView()
                }
            } else {
                Text(control.helper.state == .running
                     ? String(localized: "Fan control is not available on this Mac.")
                     : String(localized: "Fan control needs the helper. The window explains how to set it up."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var followLine: String? {
        guard context.control.uses(.custom),
              let value = context.store.sensors.summary?.value(for: context.settings.stored.fan.sensor) else { return nil }
        return String(localized: "Following \(Format.temperature(value, unit: context.unit))")
    }
}

/// Fixed speed, from the fan's minimum to its maximum.
private struct FixedSpeedRow: View {
    let context: AppContext

    var body: some View {
        let control = context.control
        let percent = context.settings.stored.fan.constantPercent
        HStack(spacing: 8) {
            Slider(value: Binding(get: { percent }, set: { control.setConstant(percent: $0) }), in: 0...100, step: 5)
                .controlSize(.small)
                .accessibilityLabel(String(localized: "Fixed fan speed"))
            Text(label(percent)).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 74, alignment: .trailing)
        }
    }

    private func label(_ percent: Double) -> String {
        guard let fan = context.store.fans.current.first else { return "\(Int(percent))%" }
        return "\(Format.rpm(CurveMath.rpm(percent: percent, minimum: fan.minimumRPM, maximum: fan.maximumRPM))) rpm"
    }
}

/// Which saved curve Custom runs, and what it follows now.
private struct CustomCurveRow: View {
    let context: AppContext
    let followLine: String?

    var body: some View {
        let control = context.control
        let saved = context.settings.stored.fan.saved
        let active = control.activeSavedCurve
        HStack(spacing: 8) {
            if saved.isEmpty {
                Text("Save curves on the Fans page to pick them here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Picker(String(localized: "Curve"), selection: Binding<String?>(
                    get: { active },
                    set: { name in
                        if let preset = saved.first(where: { $0.name == name }) { control.applySavedCurve(preset) }
                    }
                )) {
                    if active == nil { Text("Unsaved curve").tag(String?.none) }
                    ForEach(saved, id: \.name) { preset in
                        Text(preset.name).tag(Optional(preset.name))
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            Spacer(minLength: 6)
            if let followLine {
                Text(followLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// CPU, Memory, GPU and Battery or Network as four small tiles.
private struct LoadGrid: View {
    let context: AppContext

    var body: some View {
        let store = context.store
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                MiniTile(module: .cpu, value: wholePercent(store.cpu.current?.usage), unit: "%",
                         detail: store.sensors.summary?.cpuHottest.map { Format.temperature($0, unit: context.unit) } ?? "",
                         fraction: store.cpu.current?.usage)
                let memory = store.memory.current
                MiniTile(module: .memory, value: wholePercent(memory?.usage), unit: "%",
                         detail: memory.map { "\(Format.gigabytes($0.used)) GB" } ?? "",
                         fraction: memory?.usage,
                         level: memory?.pressure == .critical ? .critical : memory?.pressure == .warning ? .warning : .normal)
            }
            GridRow {
                if store.availability.hasGPU {
                    MiniTile(module: .gpu, value: wholePercent(store.gpu.current?.device), unit: "%",
                             detail: store.sensors.summary?.gpu.map { Format.temperature($0, unit: context.unit) } ?? "",
                             fraction: store.gpu.current?.device)
                }
                if let battery = store.battery.current {
                    MiniTile(module: .battery, value: "\(battery.percent)", unit: "%",
                             detail: store.battery.flow?.systemWatts.map { Format.watts($0) } ?? battery.state.title,
                             fraction: Double(battery.percent) / 100,
                             level: BatteryText.level(battery),
                             tint: .green)
                }
            }
        }
    }
}

private struct MiniTile: View {
    let module: Module
    let value: String
    let unit: String
    let detail: String
    var fraction: Double?
    var level = ValueLevel.normal
    var tint: Color?

    var body: some View {
        Card(padding: 11) {
            CardHeader(symbol: module.symbol, title: module.title, tint: module.tint) { Text(detail).monospacedDigit() }
            BigValue(value: value, unit: unit, size: 24, color: LevelColor.color(level, fallback: .primary))
            if let fraction {
                CapsuleBar(fraction: fraction, tint: level == .normal ? tint : LevelColor.color(level, fallback: .accentColor), height: 5)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the whole Mac uses and where it comes from. Which apps use it stands below.
private struct PanelPowerCard: View {
    let context: AppContext

    var body: some View {
        let model = context.store.battery
        Card(padding: 12) {
            HStack(alignment: .firstTextBaseline) {
                BigValue(value: model.flow?.systemWatts.map { Format.decimal("%.1f", $0) } ?? "–", unit: "W", size: 26)
                Spacer()
                Text("Whole Mac").font(.callout).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Sparkline(history: model.powerHistory, maximum: nil, height: 44)
            if let battery = model.current {
                Divider()
                PowerFlowView(flow: model.flow ?? battery.flow, percent: battery.percent)
                AccessoryRows(model: model)
            } else if model.flow == .notPublished {
                InlineNotice(text: String(localized: "This Mac does not report its power use."))
            }
        }
    }
}

private struct PanelBatteryCard: View {
    let context: AppContext

    var body: some View {
        let model = context.store.battery
        if let battery = model.current {
            Card(padding: 12) {
                BatteryHero(model: model, battery: battery, limit: context.control.nativeChargeLimit, compact: true)
                if !context.control.nativeChargeOptions.isEmpty {
                    // Label above the control: side by side, it had a few points left and wrapped one letter per line.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Charge limit").font(.caption).foregroundStyle(.secondary)
                        NativeChargeLimitPicker(control: context.control).frame(maxWidth: .infinity)
                        ChargeLimitStatus(control: context.control)
                        if let error = context.control.nativeChargeError { InlineNotice(text: error, level: .warning) }
                    }
                }
                Divider()
                PowerFlowView(flow: model.flow ?? battery.flow, percent: battery.percent)
                AccessoryRows(model: model)
            }
        }
    }
}

extension View {
    /// A round icon button: Liquid Glass on macOS 26 and later, borderless before it.
    @ViewBuilder
    func glassIconButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            buttonStyle(.borderless).font(.title3)
        }
    }
}
