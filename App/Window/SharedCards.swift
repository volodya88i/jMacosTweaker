import Core
import SwiftUI

// Cards shared by the main window and the menu bar panels, so both always say the same thing.

/// One metric: icon and title, a big number, one line of detail, and recent history.
struct MetricTile: View {
    let module: Module
    let value: String
    var unit = "%"
    let detail: String
    let history: History
    var maximum: Float? = 100
    var level = ValueLevel.normal
    let accessibility: String

    var body: some View {
        Card {
            CardHeader(symbol: module.symbol, title: module.title, tint: module.tint)
            VStack(alignment: .leading, spacing: 2) {
                BigValue(value: value, unit: unit, color: LevelColor.color(level, fallback: .primary))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Sparkline(history: history, maximum: maximum, tint: level == .normal ? nil : LevelColor.color(level, fallback: .accentColor), height: 34)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibility)
    }
}

func wholePercent(_ fraction: Double?) -> String {
    fraction.map { "\(Int(($0 * 100).rounded()))" } ?? "–"
}

// MARK: Temperature

/// The four temperatures that matter, each with a bar that turns orange and red as it climbs.
struct TemperatureRows: View {
    let context: AppContext

    var body: some View {
        let summary = context.store.sensors.summary
        let rows = TemperatureArea.allCases.compactMap { area in summary.flatMap(area.value).map { (area, $0) } }
        VStack(spacing: 9) {
            ForEach(rows, id: \.0) { area, celsius in
                let level = LevelColor.temperatureLevel(celsius)
                HStack(spacing: 10) {
                    // Doubles as the legend of the chart below.
                    Circle().fill(TemperatureChart.color(area)).frame(width: 7, height: 7)
                    Text(area == .cpu ? String(localized: "CPU hottest") : area.title)
                        .frame(width: 86, alignment: .leading)
                        .lineLimit(1)
                    // State colors, not the graph color: a bar that means "fine" should not look like an alarm.
                    CapsuleBar(fraction: (celsius - 20) / 85, tint: LevelColor.color(level, fallback: .green))
                    Text(Format.temperature(celsius, unit: context.unit))
                        .monospacedDigit()
                        .foregroundStyle(LevelColor.color(level, fallback: .primary))
                        .frame(width: 42, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            TemperatureNotes(context: context)
        }
    }
}

struct TemperatureCard: View {
    let context: AppContext

    var body: some View {
        Card(fillsHeight: true) {
            // Only the header leads to the page, because the chart below reads values while the mouse is held.
            Button { context.openWindow(.sensors) } label: {
                CardHeader(symbol: "thermometer.medium", title: String(localized: "Temperature"), tint: Module.temperature.tint) {
                    if let hottest = context.store.sensors.summary?.hottest {
                        Text("Hottest \(Format.temperature(hottest, unit: context.unit))")
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(UndimmedButtonStyle())
            .help(String(localized: "Open Sensors"))
            TemperatureRows(context: context)
            Spacer(minLength: 4)
            TemperatureChart(context: context, height: 54, showsLegend: false)
        }
    }
}

/// Recent temperatures of each area in one chart, one system color per area. The legend repeats each color with the
/// current value, so a reading never depends on telling colors apart alone. Press and hold to read any moment.
struct TemperatureChart: View {
    let context: AppContext
    var height: CGFloat = 70
    /// Off where the same areas are already listed with their values right above.
    var showsLegend = true

    static func color(_ area: TemperatureArea) -> Color {
        switch area {
        case .cpu: .orange
        case .gpu: .purple
        case .ssd: .teal
        case .battery: .green
        }
    }

    /// The vertical range, in whole tens of degrees.
    struct Scale {
        let bottom: Float, top: Float

        @MainActor init?(_ sensors: SensorsModel, _ areas: [TemperatureArea]) {
            var low = Float.infinity, high = -Float.infinity
            for area in areas {
                sensors.areaHistory[area]?.forEach { value in
                    guard !value.isNaN else { return }
                    low = min(low, value)
                    high = max(high, value)
                }
            }
            guard low.isFinite, high.isFinite else { return nil }
            bottom = floor(low / 10) * 10
            top = max(ceil(high / 10) * 10, bottom + 10)
        }

        func y(_ value: Float, _ height: CGFloat) -> CGFloat {
            height - CGFloat((value - bottom) / (top - bottom)) * height
        }
    }

    var body: some View {
        let sensors = context.store.sensors
        let areas = TemperatureArea.allCases.filter { sensors.areaHistory[$0] != nil }
        let scale = Scale(sensors, areas)
        let count = sensors.summaryTimes.count, total = sensors.summaryTimes.total
        let histories = areas.compactMap { area in sensors.areaHistory[area].map { (color: NSColor(Self.color(area)), values: $0) } }
        let bottom = Double(scale?.bottom ?? 0), top = Double(scale?.top ?? 1)
        VStack(alignment: .leading, spacing: 8) {
            if showsLegend { legend(areas, sensors) }
            ZStack {
                // The lines only move up and down, when the range changes. The curves also move along with time.
                GraphPicture(newest: 0, across: 1, bottom: bottom, top: top) { Self.drawGrid(in: $0, size: $1, scale: scale) }
                GraphPicture(newest: total, across: GraphSpace.across(count), bottom: bottom, top: top) {
                    Self.drawCurves(in: $0, size: $1, histories: histories, count: count, scale: scale)
                }
            }
            // The ruler is a view of its own on top. The curves below are not drawn again while the pointer moves.
            .overlay { TemperatureRuler(context: context, areas: areas) }
            .frame(height: height)
        }
        .zIndex(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Temperature history"))
    }

    private func legend(_ areas: [TemperatureArea], _ sensors: SensorsModel) -> some View {
        HStack(spacing: 12) {
            ForEach(areas) { area in
                HStack(spacing: 4) {
                    Circle().fill(Self.color(area)).frame(width: 7, height: 7)
                    Text(area.title).foregroundStyle(.secondary)
                    Text(Format.temperature(sensors.summary.flatMap(area.value), unit: context.unit)).monospacedDigit()
                }
                .font(.caption)
                .lineLimit(1)
            }
        }
    }

    private static func drawGrid(in context: CGContext, size: CGSize, scale: Scale?) {
        guard let scale else { return }
        for line in stride(from: scale.bottom, through: scale.top, by: 10) {
            context.move(to: CGPoint(x: 0, y: scale.y(line, size.height)))
            context.addLine(to: CGPoint(x: size.width, y: scale.y(line, size.height)))
        }
        context.setStrokeColor(NSColor.secondaryLabelColor.faded(0.2).cgColor)
        context.setLineWidth(0.5)
        context.strokePath()
    }

    private static func drawCurves(in context: CGContext, size: CGSize, histories: [(color: NSColor, values: History)], count: Int, scale: Scale?) {
        guard let scale, count > 1 else { return }
        context.setLineWidth(1.5)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for history in histories {
            var drawing = false
            var position = count - history.values.count
            history.values.forEach { value in
                defer { position += 1 }
                guard !value.isNaN else {
                    drawing = false
                    return
                }
                let point = CGPoint(x: GraphSpace.x(position, of: count, width: size.width), y: scale.y(value, size.height))
                if drawing { context.addLine(to: point) } else { context.move(to: point) }
                drawing = true
            }
            context.setStrokeColor(history.color.cgColor)
            context.strokePath()
        }
    }
}

// MARK: Fans

/// One fan, the way a fan utility shows it: mode, big speed, and a bar between the limits written under its ends.
struct FanTile: View {
    let fan: FanSnapshot
    let controlled: Bool
    var target: Double?
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            HStack(spacing: 6) {
                WhileVisible { SpinningFan(share: fan.actualRPM > 0 ? Self.fraction(fan) : nil, isVisible: $0) }
                Text("Fan \(fan.index + 1)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if controlled {
                    StatusBadge(text: String(localized: "Manual"), color: .accentColor)
                } else {
                    StatusBadge(text: String(localized: "Auto"))
                }
            }
            if fan.actualRPM == 0 {
                BigValue(value: String(localized: "Stopped"), size: compact ? 24 : 28, color: .secondary)
            } else {
                BigValue(value: Format.rpm(fan.actualRPM), unit: "rpm", size: compact ? 24 : 28)
            }
            CapsuleBar(fraction: Self.fraction(fan))
            HStack {
                Text("Min \(Format.rpm(fan.minimumRPM))")
                Spacer()
                if let target, controlled {
                    Text("Target \(Format.rpm(target))")
                    Spacer()
                }
                Text("Max \(Format.rpm(fan.maximumRPM))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// Between the slowest and the highest speed, like the labels. A turning fan always shows a little, a stopped one nothing.
    static func fraction(_ fan: FanSnapshot) -> Double {
        guard fan.actualRPM > 0, fan.maximumRPM > fan.minimumRPM else { return 0 }
        return max((fan.actualRPM - fan.minimumRPM) / (fan.maximumRPM - fan.minimumRPM), 0.001)
    }
}

/// All fans side by side.
struct FansGrid: View {
    let context: AppContext
    var compact = false

    var body: some View {
        let status = context.control.helper.status
        let fans = context.store.fans.current
        if fans.isEmpty {
            Text("Waiting for fan readings…").foregroundStyle(.secondary)
        } else {
            Grid(horizontalSpacing: compact ? 18 : 24, verticalSpacing: 14) {
                ForEach(Array(stride(from: 0, to: fans.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(fans[start..<min(start + 2, fans.count)], id: \.index) { fan in
                            FanTile(
                                fan: fan,
                                controlled: status?.fansUnderControl.contains(fan.index) == true,
                                target: status?.targets[fan.index],
                                compact: compact
                            )
                        }
                    }
                }
            }
        }
    }
}

// MARK: Battery

enum BatteryText {
    static func detail(_ battery: BatterySnapshot, limit: Int? = nil, flow: PowerFlow? = nil) -> String {
        if battery.state == .charging, let limit, limit < 100, let minutes = LivePowerMath.minutesToLimit(
            percent: battery.percent, limit: limit, fullCapacityMilliampHours: battery.fullChargeCapacity,
            volts: battery.voltage, batteryWatts: flow?.chargingWatts
        ) {
            return String(localized: "About \(Format.duration(minutes: minutes)) to \(limit)%")
        }
        switch battery.state {
        case .charging:
            return battery.minutesToFull.map { String(localized: "Charging · \(Format.duration(minutes: $0)) to full") } ?? battery.state.title
        case .discharging:
            return battery.minutesToEmpty.map { String(localized: "\(Format.duration(minutes: $0)) remaining") } ?? battery.state.title
        case .notCharging:
            if battery.fullyCharged { return String(localized: "Fully charged") }
            if let limit, limit < 100, battery.percent >= limit - 1 { return String(localized: "Held at the \(limit)% limit") }
            return battery.state.title
        }
    }

    static func symbol(_ battery: BatterySnapshot) -> String {
        battery.state == .charging ? "battery.100percent.bolt" : symbol(percent: battery.percent)
    }

    static func symbol(percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    static func level(_ battery: BatterySnapshot) -> ValueLevel {
        guard battery.state == .discharging else { return .normal }
        if battery.percent <= SystemStatus.lowBatteryPercent { return .critical }
        if battery.percent <= 20 { return .warning }
        return .normal
    }
}

/// Charge, state and the limit marker.
struct BatteryHero: View {
    let model: BatteryModel
    let battery: BatterySnapshot
    var limit: Int?
    var compact = false

    var body: some View {
        let level = BatteryText.level(battery)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: BatteryText.symbol(battery))
                    .contentTransition(.symbolEffect(.replace))
                    .font(.system(size: compact ? 26 : 34))
                    .foregroundStyle(level == .normal ? (battery.state == .charging ? Color.green : .primary) : LevelColor.color(level, fallback: .primary))
                    .symbolRenderingMode(.hierarchical)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    BigValue(value: "\(battery.percent)", unit: "%", size: compact ? 26 : 34)
                    Text(BatteryText.detail(battery, limit: limit, flow: model.flow))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            CapsuleBar(
                fraction: Double(battery.percent) / 100,
                tint: LevelColor.color(level, fallback: .green),
                height: 8,
                marker: limit.flatMap { $0 < 100 ? Double($0) / 100 : nil }
            )
        }
        .motion(Motion.layout, value: battery.state)
        .accessibilityElement(children: .combine)
    }
}

/// Where the power goes: adapter, Mac and battery, with watts on each path.
struct PowerFlowView: View {
    let flow: PowerFlow
    var percent: Int?

    var body: some View {
        switch flow {
        case let .onBattery(system):
            HStack(spacing: 0) {
                node(percent.map { BatteryText.symbol(percent: $0) } ?? "battery.75percent", String(localized: "Battery"))
                arrow(system)
                node("laptopcomputer", String(localized: "Mac"))
            }
        case let .adapterCharging(adapter, system, battery):
            HStack(spacing: 0) {
                node("powerplug.fill", String(localized: "Adapter"), detail: Format.watts(adapter))
                arrow(system)
                node("laptopcomputer", String(localized: "Mac"))
                arrow(battery, color: .green)
                node("battery.100percent.bolt", String(localized: "Battery"), color: .green)
            }
        case let .adapterOnly(adapter, system):
            HStack(spacing: 0) {
                node("powerplug.fill", String(localized: "Adapter"), detail: Format.watts(adapter))
                arrow(system)
                node("laptopcomputer", String(localized: "Mac"))
                arrow(0)
                node(percent.map { BatteryText.symbol(percent: $0) } ?? "battery.100percent", String(localized: "Battery"), dim: true)
            }
        case let .batteryAssist(adapter, system, battery):
            HStack(spacing: 0) {
                node("powerplug.fill", String(localized: "Adapter"), detail: Format.watts(adapter))
                arrow(adapter)
                node("laptopcomputer", String(localized: "Mac"), detail: Format.watts(system))
                arrow(battery, reversed: true, color: .orange)
                node("battery.50percent", String(localized: "Battery"), color: .orange)
            }
        case .desktop:
            EmptyView() // Shown only with a battery.
        case .notPublished:
            InlineNotice(text: String(localized: "This Mac does not report where its power goes."))
        case .inconsistent:
            InlineNotice(text: String(localized: "Power figures do not add up right now, so none are shown. This is normal for about 30 seconds after plugging in."))
        }
    }

    private func node(_ symbol: String, _ title: String, detail: String? = nil, color: Color = .primary, dim: Bool = false) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(color)
                .frame(height: 24)
            Text(title).font(.caption)
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).monospacedDigit() }
        }
        .opacity(dim ? 0.45 : 1)
        .frame(minWidth: 58)
    }

    private func arrow(_ watts: Double, reversed: Bool = false, color: Color? = nil) -> some View {
        VStack(spacing: 2) {
            Text(watts == 0 ? String(localized: "0 W") : Format.watts(watts))
                .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(color == .orange ? .orange : .primary)
            WhileVisible { PowerStream(watts: watts, isReversed: reversed, color: color.map { NSColor($0) } ?? .secondaryLabelColor, isVisible: $0) }
                .frame(maxWidth: 150)
                .accessibilityHidden(true)
        }
        .opacity(watts == 0 ? 0.45 : 1)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 14)
    }
}

/// Devices the Mac is powering, each with its live draw. They are part of system load, so the Mac's own share is shown too.
struct AccessoryRows: View {
    let model: BatteryModel

    var body: some View {
        if !model.accessories.isEmpty {
            InfoRows(items: model.accessories.map { accessory in
                InfoRows.Item(
                    title: accessory.name.map { String(localized: "\($0), port \(accessory.port)") } ?? String(localized: "Accessory, port \(accessory.port)"),
                    value: Format.watts(accessory.watts)
                )
            } + (model.macWatts.map { [InfoRows.Item(title: String(localized: "Mac itself"), value: Format.watts($0))] } ?? []))
        }
    }
}

struct BatteryCard: View {
    let context: AppContext

    var body: some View {
        let model = context.store.battery
        if let battery = model.current {
            Card(fillsHeight: true) {
                CardHeader(symbol: BatteryText.symbol(battery), title: String(localized: "Battery"), tint: Module.battery.tint) {
                    if let health = battery.health { Text("Maximum capacity \(Format.percent(health))") }
                }
                BatteryHero(model: model, battery: battery, limit: context.control.nativeChargeLimit)
                Spacer(minLength: 0)
                Divider()
                PowerFlowView(flow: model.flow ?? battery.flow, percent: battery.percent)
                AccessoryRows(model: model)
            }
        }
    }
}
