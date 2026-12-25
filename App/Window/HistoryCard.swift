import AppKit
import Core
import SwiftUI

/// What one chart shows, read from the history in one go.
struct HistoryPage: Sendable {
    var span: HistorySpan?
    var start = Date.distantPast
    var end = Date.distantPast
    var step = 1
    var points: [HistoryPoint] = []
    var events: [HistoryEvent] = []
    var apps: [HistoryTotal] = []
    var wattHours: Double?
    var first: Date?

    var length: TimeInterval { max(end.timeIntervalSince(start), 1) }

    static func load(_ span: HistorySpan, from store: HistoryStore, now: Date = Date()) async -> HistoryPage {
        var page = HistoryPage()
        page.span = span
        page.step = span.step
        page.end = now
        page.start = now.addingTimeInterval(-Double(span.minutes) * 60)
        page.points = await store.points(from: page.start, to: now, step: span.step).filter { $0.start >= page.start }
        page.events = await store.events(from: page.start, to: now)
        let totals = await store.totals(from: page.start, to: now)
        page.apps = totals.apps
        page.wattHours = totals.wattHours
        page.first = await store.firstRecord()
        return page
    }

    /// The point under a position between 0 and 1, if anything was recorded near it.
    func point(at fraction: Double) -> HistoryPoint? {
        let time = start.addingTimeInterval(length * fraction), width = Double(step) * 60
        let nearest = points.min { abs($0.start.timeIntervalSince(time) + width / 2) < abs($1.start.timeIntervalSince(time) + width / 2) }
        guard let nearest, abs(nearest.start.timeIntervalSince(time) + width / 2) <= width else { return nil }
        return nearest
    }

    func fraction(_ point: HistoryPoint) -> Double {
        (point.start.timeIntervalSince(start) + Double(step) * 30) / length
    }
}

extension HistorySpan {
    var title: String {
        switch self {
        case .hour: String(localized: "1 h")
        case .day: String(localized: "24 h")
        case .week: String(localized: "7 days")
        case .month: String(localized: "30 days")
        }
    }

    /// Completes "In the last …".
    var sentence: String {
        switch self {
        case .hour: String(localized: "In the last hour")
        case .day: String(localized: "In the last 24 hours")
        case .week: String(localized: "In the last 7 days")
        case .month: String(localized: "In the last 30 days")
        }
    }
}

/// Temperature, the app behind it and the fans over time, then who used the most energy.
struct HistorySection: View {
    let context: AppContext
    @AppStorage("history.span") private var span = HistorySpan.day
    @State private var page = HistoryPage()
    @State private var isLoaded = false

    var body: some View {
        let insight = context.insight
        Group {
            if context.settings.stored.historyDays == 0 {
                NoticeCard(symbol: "clock.arrow.circlepath", title: String(localized: "History is off"), text: String(localized: "Turn it on in Settings to see what warmed your Mac and which app used the most energy. It stays on this Mac.")) {
                    Button(String(localized: "Open Settings")) { context.openWindow(.settings) }
                }
            } else if insight.historyFailed {
                NoticeCard(symbol: "externaldrive.badge.exclamationmark", title: String(localized: "The history cannot be saved"), text: String(localized: "Its file could not be opened. Everything else works as usual."), level: .warning) { EmptyView() }
            } else {
                HistoryCard(context: context, page: page, isLoaded: isLoaded, span: $span)
                if !page.apps.isEmpty { EnergyList(page: page, span: span) }
            }
        }
        .task(id: Reload(span: span, recorded: insight.recorded)) {
            guard let store = insight.store else { return }
            let next = await HistoryPage.load(span, from: store)
            withMotion(Motion.layout) {
                page = next
                isLoaded = true
            }
        }
    }

    private struct Reload: Hashable {
        let span: HistorySpan
        let recorded: Int
    }
}

private struct HistoryCard: View {
    let context: AppContext
    let page: HistoryPage
    let isLoaded: Bool
    @Binding var span: HistorySpan
    /// Where the pointer or the arrow keys are, as a share of the width.
    @State private var position: Double?

    private static let labels: CGFloat = 36
    private var hasFans: Bool { context.store.availability.hasFans }

    var body: some View {
        let selected = position.flatMap(page.point)
        Card {
            HStack(spacing: 10) {
                readout(selected)
                Spacer(minLength: 8)
                Picker(String(localized: "Time shown"), selection: $span) {
                    ForEach(HistorySpan.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .frame(height: 32)
            chart(selected)
        }
        .onChange(of: span) { position = nil }
    }

    @ViewBuilder private func readout(_ point: HistoryPoint?) -> some View {
        if let point {
            HStack(spacing: 8) {
                if let app = point.main?.app { UsageIcon(app: app, size: 26) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(HistoryText.title(point)).font(.subheadline.weight(.semibold))
                    Text(HistoryText.detail(point, page: page, unit: context.unit)).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .monospacedDigit()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("History").font(.subheadline.weight(.semibold))
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var hint: String {
        guard isLoaded else { return String(localized: "Reading…") }
        if let first = page.first, first > page.start.addingTimeInterval(Double(page.step) * 60) {
            return String(localized: "Recording since \(HistoryText.moment(first, relativeTo: page.end))")
        }
        return page.points.isEmpty ? String(localized: "The first minute appears shortly.") : String(localized: "Point at the chart to see what happened.")
    }

    private func chart(_ selected: HistoryPoint?) -> some View {
        // A chart of its own for each time span, so one fades into the other.
        ZStack {
            HistoryCanvas(page: page, unit: context.unit, hasFans: hasFans, labels: Self.labels)
                .id(page.span)
                .transition(.opacity)
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { geometry in
                let width = geometry.size.width - Self.labels
                if let selected {
                    Rectangle().fill(.primary.opacity(0.55))
                        .frame(width: 1, height: HistoryCanvas.lanes(hasFans: hasFans))
                        .offset(x: page.fraction(selected) * width)
                        .motion(.snappy(duration: 0.12), value: selected.start)
                }
                Color.clear.contentShape(.rect)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location): position = min(max(location.x / max(width, 1), 0), 1)
                        case .ended: position = nil
                        }
                    }
            }
        }
        .frame(height: HistoryCanvas.height(hasFans: hasFans))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(-1) }
        .onKeyPress(.rightArrow) { move(1) }
        .onKeyPress(.escape) {
            guard position != nil else { return .ignored }
            position = nil
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "History of temperature, apps and fans"))
        .accessibilityValue(selected.map { HistoryText.title($0) + ", " + HistoryText.detail($0, page: page, unit: context.unit) } ?? hint)
        .accessibilityAdjustableAction { _ = move($0 == .increment ? 1 : -1) }
    }

    /// One recorded point to the left or right, over any hole between.
    private func move(_ direction: Int) -> KeyPress.Result {
        guard !page.points.isEmpty else { return .ignored }
        let current = position.flatMap(page.point).flatMap { page.points.firstIndex(of: $0) }
        let next = current.map { min(max($0 + direction, 0), page.points.count - 1) } ?? page.points.count - 1
        position = page.fraction(page.points[next])
        return .handled
    }
}

/// Drawn once per record or change of span, never while the pointer moves.
private struct HistoryCanvas: View, Equatable {
    let page: HistoryPage
    let unit: TemperatureUnit
    let hasFans: Bool
    let labels: CGFloat

    private static let temperature: CGFloat = 96
    private static let appLane: CGFloat = 22
    private static let fanLane: CGFloat = 24
    private static let gap: CGFloat = 7
    private static let axis: CGFloat = 30
    private static let bottom = 30.0, top = 110.0, warm = 85.0
    /// Narrower blocks would have no room for an icon.
    private static let cell: CGFloat = 22

    static func lanes(hasFans: Bool) -> CGFloat { temperature + gap + appLane + (hasFans ? gap + fanLane : 0) }
    static func height(hasFans: Bool) -> CGFloat { lanes(hasFans: hasFans) + axis }

    nonisolated static func == (a: HistoryCanvas, b: HistoryCanvas) -> Bool {
        a.page.points == b.page.points && a.page.start == b.page.start && a.page.events == b.page.events && a.unit == b.unit && a.hasFans == b.hasFans
    }

    var body: some View {
        Canvas { context, size in
            let width = size.width - labels
            guard width > 0 else { return }
            grid(context, width: width)
            guard !page.points.isEmpty else { return }
            gaps(context, width: width)
            temperatures(context, width: width)
            apps(context, width: width)
            if hasFans { fans(context, width: width) }
            axis(context, width: width)
        }
    }

    private func x(_ date: Date, _ width: CGFloat) -> CGFloat { CGFloat(date.timeIntervalSince(page.start) / page.length) * width }

    private func y(_ celsius: Double) -> CGFloat {
        let share = (min(max(celsius, Self.bottom), Self.top) - Self.bottom) / (Self.top - Self.bottom)
        return Self.temperature * (1 - share)
    }

    private func label(_ text: String) -> Text { Text(text).font(.system(size: 10)).foregroundStyle(.secondary) }

    private func grid(_ context: GraphicsContext, width: CGFloat) {
        for value in [30.0, 70, 110] {
            let line = CGRect(x: 0, y: y(value) - 0.25, width: width, height: 0.5)
            context.fill(Path(line), with: .color(.primary.opacity(0.15)))
            let anchor: UnitPoint = value == 110 ? .topTrailing : value == 30 ? .bottomTrailing : .trailing
            context.draw(label(Format.temperature(value, unit: unit)), at: CGPoint(x: width + labels, y: y(value)), anchor: anchor)
        }
    }

    private func gaps(_ context: GraphicsContext, width: CGFloat) {
        for gap in HistoryLayout.gaps(page.points, events: page.events, step: page.step, until: page.end) {
            let from = x(gap.start, width), to = x(gap.end, width)
            guard to - from > 14 else { continue }
            let center = CGPoint(x: (from + to) / 2, y: Self.temperature / 4)
            if gap.isSleep {
                let moon = context.resolve(Text(Image(systemName: "moon.fill")).font(.system(size: 11)).foregroundStyle(.tertiary))
                context.draw(moon, at: CGPoint(x: center.x - (to - from > 74 ? 24 : 0), y: center.y))
                if to - from > 74 { context.draw(label(String(localized: "Asleep")), at: CGPoint(x: center.x - 13, y: center.y), anchor: .leading) }
            } else if to - from > 80 {
                context.draw(label(String(localized: "Not recorded")), at: center)
            }
        }
    }

    private func temperatures(_ context: GraphicsContext, width: CGFloat) {
        let showsRange = page.step >= 30
        for run in HistoryLayout.runs(page.points.filter { $0.hottest != nil }, step: page.step) {
            let places = run.map { CGPoint(x: page.fraction($0) * width, y: y($0.hottest ?? 0)) }
            guard let first = places.first, let last = places.last else { continue }
            var line = Path()
            line.addLines(places)
            // One lonely point still has to be visible.
            if places.count == 1 { line.addLine(to: CGPoint(x: first.x + 1.5, y: first.y)) }
            if showsRange {
                var band = Path()
                band.addLines(zip(run, places).map { CGPoint(x: $1.x, y: y($0.peak ?? $0.hottest ?? 0)) } + zip(run, places).reversed().map { CGPoint(x: $1.x, y: y($0.lowest ?? $0.hottest ?? 0)) })
                band.closeSubpath()
                context.fill(band, with: .color(.primary.opacity(0.13)))
            } else {
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: Self.temperature))
                area.addLine(to: CGPoint(x: first.x, y: Self.temperature))
                area.closeSubpath()
                context.fill(area, with: .color(.primary.opacity(0.07)))
            }
            let style = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            context.stroke(line, with: .color(.primary.opacity(0.7)), style: style)
            // The same line again in orange, visible only above the warm mark.
            var warm = context
            warm.clip(to: Path(CGRect(x: 0, y: -2, width: width, height: y(Self.warm) + 2)))
            warm.stroke(line, with: .color(.orange), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    private func apps(_ context: GraphicsContext, width: CGFloat) {
        let top = Self.temperature + Self.gap
        for block in HistoryLayout.blocks(page.points, from: page.start, to: page.end, cells: max(Int(width / Self.cell), 1)) {
            let from = x(block.start, width) + 0.75, to = x(block.end, width) - 0.75
            let frame = CGRect(x: from, y: top, width: max(to - from, 2), height: Self.appLane)
            let shape = Path(roundedRect: frame, cornerRadius: 5, style: .continuous)
            context.fill(shape, with: .color(block.level == .hot ? .orange.opacity(0.24) : .primary.opacity(0.09)))
            let icon = CGRect(x: from + (frame.width < 40 ? (frame.width - 16) / 2 : 4), y: top + 3, width: 16, height: 16)
            if let image = AppIcons.icon(block.app) {
                context.draw(Image(nsImage: image), in: icon)
            } else {
                context.draw(Text(Image(systemName: AppIcons.symbol(block.app))).font(.system(size: 10)).foregroundStyle(.secondary), at: CGPoint(x: icon.midX, y: icon.midY))
            }
            let name = context.resolve(Text(block.app.name).font(.system(size: 11)))
            let size = name.measure(in: CGSize(width: 400, height: Self.appLane))
            if size.width + 30 <= frame.width { context.draw(name, at: CGPoint(x: icon.maxX + 5, y: icon.midY), anchor: .leading) }
        }
    }

    private func fans(_ context: GraphicsContext, width: CGFloat) {
        let base = Self.lanes(hasFans: true), height = Self.fanLane
        for run in HistoryLayout.runs(page.points.filter { $0.fanShare != nil }, step: page.step) {
            let places = run.map { CGPoint(x: page.fraction($0) * width, y: base - 0.75 - CGFloat($0.fanShare ?? 0) * (height - 2)) }
            guard let first = places.first, let last = places.last else { continue }
            var line = Path()
            line.addLines(places)
            var area = line
            area.addLine(to: CGPoint(x: last.x, y: base))
            area.addLine(to: CGPoint(x: first.x, y: base))
            area.closeSubpath()
            context.fill(area, with: .color(Module.fans.tint.opacity(0.35)))
            context.stroke(line, with: .color(Module.fans.tint), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
    }

    private func axis(_ context: GraphicsContext, width: CGFloat) {
        let lanes = Self.lanes(hasFans: hasFans)
        var free: CGFloat = -8
        for event in page.events {
            guard let symbol = HistoryText.symbol(event.kind) else { continue }
            let place = min(max(x(event.time, width), 6), width - 6)
            // Symbols that would touch the one before are left out. The readout still names them.
            guard place - 6 >= free else { continue }
            context.draw(Text(Image(systemName: symbol)).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: place, y: lanes + 8))
            free = place + 7
        }
        for tick in HistoryText.ticks(page) {
            let anchor: UnitPoint = tick.fraction < 0.05 ? .bottomLeading : tick.fraction > 0.95 ? .bottomTrailing : .bottom
            context.draw(label(tick.text), at: CGPoint(x: tick.fraction * width, y: Self.height(hasFans: hasFans)), anchor: anchor)
        }
    }
}

/// Words and numbers of the chart.
enum HistoryText {
    static func title(_ point: HistoryPoint) -> String {
        let time = moment(point.start, relativeTo: Date())
        guard let main = point.main else { return time }
        return "\(time), \(main.app.name) \(main.watts.map(HeatText.watts) ?? Format.percent(main.cpu))"
    }

    static func detail(_ point: HistoryPoint, page: HistoryPage, unit: TemperatureUnit) -> String {
        var parts: [String] = []
        if let hottest = point.hottest {
            let peak = point.peak ?? hottest
            parts.append(peak - hottest >= 5 ? String(localized: "\(Format.temperature(hottest, unit: unit)), up to \(Format.temperature(peak, unit: unit))") : Format.temperature(hottest, unit: unit))
        }
        if let rpm = point.fanRPM { parts.append(rpm < 1 ? String(localized: "fans stopped") : String(localized: "fans at \(Format.rpm(rpm)) rpm")) }
        if let watts = point.watts { parts.append(String(localized: "\(HeatText.watts(watts)) in total")) }
        let end = point.start.addingTimeInterval(Double(page.step) * 60)
        parts += page.events.filter { $0.time >= point.start && $0.time < end }.compactMap(name).prefix(2)
        return parts.joined(separator: ", ")
    }

    static func symbol(_ kind: HistoryEvent.Kind) -> String? {
        switch kind {
        case .started, .stopped, .sleep, .wake: nil
        case .adapterConnected: "powerplug.fill"
        case .adapterDisconnected: "battery.75percent"
        case .scenarioStarted, .scenarioEnded: "arrow.triangle.branch"
        case .fanMode: "fan.fill"
        case .protection: "exclamationmark.shield.fill"
        }
    }

    static func name(_ event: HistoryEvent) -> String? {
        switch event.kind {
        case .started, .stopped, .sleep, .wake: nil
        case .adapterConnected: String(localized: "power adapter connected")
        case .adapterDisconnected: String(localized: "power adapter disconnected")
        case .scenarioStarted: String(localized: "scenario \(event.detail ?? "") started")
        case .scenarioEnded: String(localized: "scenario \(event.detail ?? "") ended")
        case .fanMode: String(localized: "fans set to \(event.detail ?? "")")
        case .protection: String(localized: "overheating protection")
        }
    }

    /// "11:20" today, "Yesterday 11:20", "Mon 11:20" within a week, a date before that.
    static func moment(_ date: Date, relativeTo now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ...0: return time
        case 1: return String(localized: "Yesterday \(time)")
        case 2..<7: return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        default: return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
        }
    }

    struct Tick {
        let fraction: Double
        let text: String
    }

    static func ticks(_ page: HistoryPage) -> [Tick] {
        let isLong = page.length > 2 * 86400
        return (0...4).map { index in
            let fraction = Double(index) / 4
            guard index < 4 else { return Tick(fraction: 1, text: String(localized: "Now")) }
            let date = page.start.addingTimeInterval(page.length * fraction)
            let text = isLong ? date.formatted(.dateTime.day().month(.abbreviated)) : index == 0 && page.length > 7200 ? moment(date, relativeTo: page.end) : date.formatted(date: .omitted, time: .shortened)
            return Tick(fraction: fraction, text: text)
        }
    }
}

/// Apps by energy over the time shown above.
private struct EnergyList: View {
    let page: HistoryPage
    let span: HistorySpan
    @State private var showsAll = false

    var body: some View {
        let hasWatts = page.apps.contains { $0.wattHours != nil }
        let shown = showsAll ? page.apps.prefix(40) : page.apps.prefix(5)
        let listed = page.apps.reduce(0) { $0 + ($1.wattHours ?? 0) }
        let rest = hasWatts ? page.wattHours.map { max($0 - listed, 0) } : nil
        let hidden = page.apps.dropFirst(shown.count).reduce(0) { $0 + ($1.wattHours ?? 0) }
        let largest = max(page.apps.map(amount).max() ?? 0, (rest ?? 0) + hidden, 0.001)
        Card {
            HStack {
                Text(hasWatts ? String(localized: "Used the Most Energy") : String(localized: "Used the Processor the Most")).font(.headline)
                Spacer()
                Text(hasWatts ? page.wattHours.map { "\(span.sentence): \(HeatText.wattHours($0))" } ?? span.sentence : span.sentence)
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            VStack(spacing: 8) {
                ForEach(shown) { entry in
                    row(name: entry.app.name, active: Format.duration(minutes: entry.minutes), fraction: amount(entry) / largest, amount: text(entry)) { UsageIcon(app: entry.app) }
                }
                if let rest {
                    row(name: String(localized: "macOS, display and other"), active: nil, fraction: (rest + hidden) / largest, amount: HeatText.wattHours(rest + hidden)) {
                        SettingsIcon(symbol: "macbook", color: .gray, size: 17).frame(width: 20, height: 20)
                    }
                }
            }
            if page.apps.count > 5 {
                Button(showsAll ? String(localized: "Show Fewer") : String(localized: "Show All")) { withMotion(Motion.layout) { showsAll.toggle() } }
                    .buttonStyle(.link)
            }
        }
    }

    private func amount(_ entry: HistoryTotal) -> Double { entry.wattHours ?? entry.coreHours }

    private func text(_ entry: HistoryTotal) -> String {
        entry.wattHours.map(HeatText.wattHours) ?? Format.duration(minutes: Int(entry.coreHours * 60))
    }

    private func row(name: String, active: String?, fraction: Double, amount: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 10) {
            icon()
            Text(name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let active { Text(active).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            CapsuleBar(fraction: fraction, tint: .secondary, height: 5).frame(width: 130)
            Text(amount).monospacedDigit().frame(width: 62, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
