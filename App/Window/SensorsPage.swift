import Core
import SwiftUI

struct SensorsPage: View {
    let context: AppContext
    @State private var search = Self.startingSearch
    @State private var showAll = Self.startsWithAll

    /// Debug builds take `--all-sensors`, to look at and measure the long list.
    private static var startsWithAll: Bool {
        #if DEBUG
        CommandLine.arguments.contains("--all-sensors")
        #else
        false
        #endif
    }

    /// Debug builds take `--search <text>`, to look at the results without typing.
    private static var startingSearch: String {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--search"), arguments.indices.contains(flag + 1) { return arguments[flag + 1] }
        #endif
        return ""
    }

    private var model: SensorsModel { context.store.sensors }

    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private func matches(_ descriptor: SensorDescriptor) -> Bool {
        query.isEmpty || descriptor.name.localizedCaseInsensitiveContains(query) || descriptor.group.title.localizedCaseInsensitiveContains(query)
    }

    private var rawGroups: [(group: SensorGroup, rows: [SensorDescriptor])] {
        let matching = model.descriptors.filter(matches)
        return SensorGroup.allCases.compactMap { group in
            let rows = matching.filter { $0.group == group }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return rows.isEmpty ? nil : (group, rows)
        }
    }

    /// Curated rows as ordinary descriptors, so both lists share one row view.
    private var curatedRows: [SensorDescriptor] {
        model.curated.map { SensorDescriptor(id: $0.id, name: $0.name, group: $0.section, kind: .temperature) }.filter(matches)
    }

    private var isListEmpty: Bool { showAll ? rawGroups.isEmpty : curatedRows.isEmpty }

    private var subtitle: String {
        showAll
            ? String(localized: "\(model.descriptors.count) sensors. Names come from observation, not from Apple.")
            : String(localized: "Groups come from load tests on real hardware, not from Apple.")
    }

    var body: some View {
        // The list reaches up behind the title bar, as on every other page, and the controls are laid over it. Above a list
        // that starts lower down macOS paints the title bar gray, which flashed on a black page.
        list
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    controls
                    Divider()
                }
                .background { Color.clear.modifier(PageFill()).ignoresSafeArea() }
            }
            .modifier(Entrance())
            .sampling(showAll ? [.temperatureFull, .electrical, .fans] : [.temperatureFull, .fans], every: 2, engine: context.engine)
    }

    /// In the page rather than the toolbar, so switching to this page does not rebuild the window's toolbar.
    private var controls: some View {
        HStack(spacing: 12) {
            Picker(String(localized: "Sensors shown"), selection: $showAll) {
                Text("Main").tag(false)
                Text("All").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help(String(localized: "Main shows the sensors that matter. All lists every raw sensor."))
            Spacer()
            TextField(String(localized: "Search sensors"), text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
            Button {
                model.resetStatistics()
            } label: {
                Label(String(localized: "Reset Min and Max"), systemImage: "arrow.counterclockwise")
            }
            .help(String(localized: "Starts minimum, average and maximum over from now"))
        }
        .padding(.horizontal, Tokens.Size.pagePadding)
        .padding(.vertical, 10)
    }

    /// Rows are made as they scroll into view, because All has hundreds of them.
    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                if showAll {
                    ForEach(rawGroups, id: \.group) { sensorSection($0.group.title, $0.rows) }
                } else {
                    if !curatedRows.isEmpty { sensorSection(String(localized: "Temperature"), curatedRows) }
                    if !context.store.fans.current.isEmpty, query.isEmpty { fanSection }
                }
                if !isListEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Tokens.Size.pagePadding)
            .padding(.bottom, Tokens.Size.pagePadding)
        }
        .overlay {
            if model.descriptors.isEmpty, model.summary != nil {
                ContentUnavailableView(model.gaps.first ?? "", systemImage: "thermometer.medium")
            } else if model.descriptors.isEmpty {
                ContentUnavailableView(String(localized: "Reading sensors…"), systemImage: "thermometer.medium")
            } else if isListEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    private func sensorSection(_ title: String, _ rows: [SensorDescriptor]) -> some View {
        Section {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, descriptor in
                SensorRow(context: context, descriptor: descriptor)
                    .modifier(TableRow(index: index, count: rows.count))
            }
        } header: {
            TableHeader(title: title, showsColumns: true)
        }
    }

    private var fanSection: some View {
        let fans = context.store.fans.current
        return Section {
            ForEach(Array(fans.enumerated()), id: \.element.index) { index, fan in
                HStack {
                    Text("Fan \(fan.index + 1)")
                    Spacer()
                    Text(Format.fanSpeed(fan.actualRPM)).monospacedDigit()
                }
                .modifier(TableRow(index: index, count: fans.count))
            }
        } header: {
            TableHeader(title: String(localized: "Fans"), showsColumns: false)
        }
    }
}

// MARK: Table

private enum Column {
    static let value: CGFloat = 54
    static let now: CGFloat = 60
    static let pin: CGFloat = 26
    static let spacing: CGFloat = 2
}

/// Stays at the top while its section scrolls by, so the columns are always named.
private struct TableHeader: View {
    let title: String
    let showsColumns: Bool

    var body: some View {
        HStack(spacing: Column.spacing) {
            Text(title).fontWeight(.semibold)
            Spacer()
            if showsColumns {
                Text("Min").frame(width: Column.value, alignment: .trailing)
                Text("Avg").frame(width: Column.value, alignment: .trailing)
                Text("Max").frame(width: Column.value, alignment: .trailing)
                Text("Now").frame(width: Column.now, alignment: .trailing)
                Spacer().frame(width: Column.pin)
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, Tokens.Size.cardPadding)
        .padding(.top, 14)
        .padding(.bottom, 7)
        .modifier(PageFill())
    }
}

/// The page's own color, so rows disappear under a header that stays in place.
private struct PageFill: ViewModifier {
    @Environment(\.surfaces) private var surfaces

    func body(content: Content) -> some View {
        content.background(surfaces.map { AnyShapeStyle($0.page) } ?? AnyShapeStyle(.background))
    }
}

/// One row's part of a card: every second row is shaded edge to edge, and only the first and last have rounded corners.
/// The striped system list rounds every stripe by itself and carries them on below the last row.
private struct TableRow: ViewModifier {
    let index: Int
    let count: Int
    @Environment(\.surfaces) private var surfaces

    private var isLast: Bool { index == count - 1 }

    func body(content: Content) -> some View {
        let radius = Tokens.Size.cardRadius
        let top = index == 0 ? radius : 0, bottom = isLast ? radius : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous
        )
        content
            .padding(.horizontal, Tokens.Size.cardPadding)
            .frame(height: 28)
            .background {
                shape.fill(surfaces.map { AnyShapeStyle($0.card) } ?? AnyShapeStyle(.background.secondary))
                if !index.isMultiple(of: 2) { shape.fill(.primary.opacity(0.035)) }
            }
            .overlay {
                if let surfaces {
                    // The outline of the whole card. Each row draws it past its open sides and cuts it off there.
                    shape
                        .strokeBorder(surfaces.edge)
                        .padding(.top, index == 0 ? 0 : -2)
                        .padding(.bottom, isLast ? 0 : -2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .mask(Rectangle())
                        .allowsHitTesting(false)
                }
            }
            .padding(.bottom, isLast ? 10 : 0)
    }
}

private struct SensorRow: View {
    let context: AppContext
    let descriptor: SensorDescriptor

    private var stats: SensorStats? { context.store.sensors.stats[descriptor.id] }

    private var isStale: Bool {
        guard let stats else { return true }
        return ProcessInfo.processInfo.systemUptime - stats.lastSeen > SensorsModel.staleAfter
    }

    private var isPinned: Bool {
        context.settings.widget(.temperature).pinnedSensor == descriptor.id
    }

    private func text(_ value: Double?) -> String {
        guard let value else { return "–" }
        return Format.sensorValue(value, kind: descriptor.kind, unit: context.unit)
    }

    var body: some View {
        let level = descriptor.kind == .temperature && !isStale ? LevelColor.temperatureLevel(stats?.latest) : .normal
        HStack(spacing: Column.spacing) {
            Text(descriptor.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Group {
                Text(text(stats?.minimum)).frame(width: Column.value, alignment: .trailing)
                Text(text(stats?.average)).frame(width: Column.value, alignment: .trailing)
                Text(text(stats?.maximum)).frame(width: Column.value, alignment: .trailing)
            }
            .foregroundStyle(.secondary)
            // No current reading: the sensor's cluster is powered down, or it vanished. A dash, not an old value.
            Text(isStale ? "–" : text(stats?.latest))
                .fontWeight(.medium)
                .foregroundStyle(isStale ? Color.secondary : LevelColor.color(level, fallback: .primary))
                .frame(width: Column.now, alignment: .trailing)
            pinButton.frame(width: Column.pin, alignment: .trailing)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var pinButton: some View {
        if descriptor.kind == .temperature {
            // Read once, outside the update: reading settings while they are being changed is an exclusivity violation.
            let pinned = isPinned
            Button {
                context.settings.updateWidget(.temperature) { config in
                    config.pinnedSensor = pinned ? nil : descriptor.id
                    if !pinned { config.enabled = true }
                }
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Show this sensor in the Temperature menu bar module"))
            .accessibilityLabel(pinned ? String(localized: "Unpin \(descriptor.name)") : String(localized: "Pin \(descriptor.name) to the menu bar"))
        } else {
            // An empty branch takes no room, and the columns of this row would move out of line.
            Color.clear.frame(height: 1)
        }
    }
}
