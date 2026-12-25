import AppKit
import Core
import SwiftUI

/// What an app can use, in the order of the table's columns.
enum UsageColumn: CaseIterable, Identifiable {
    case cpu, gpu, memory, power

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .gpu: String(localized: "GPU")
        case .memory: String(localized: "Memory")
        case .power: String(localized: "Power")
        }
    }

    func value(_ usage: AppUsage) -> Double {
        switch self {
        case .cpu: usage.cpu
        case .gpu: usage.gpuShare
        case .memory: Double(usage.memory)
        case .power: usage.watts ?? 0
        }
    }

    /// `gpu` is the load of the whole GPU, of which the app has a share. "–" stands for next to nothing.
    func text(_ usage: AppUsage, gpu: Double?) -> String {
        switch self {
        case .cpu: usage.cpu < 0.005 ? "–" : Format.percent(usage.cpu)
        case .gpu: usage.gpuShare * (gpu ?? 0) < 0.005 ? "–" : Format.percent(usage.gpuShare * (gpu ?? 0))
        case .memory: usage.memory == 0 ? "–" : Format.memory(usage.memory)
        case .power: (usage.watts ?? 0) < 0.05 ? "–" : HeatText.watts(usage.watts ?? 0)
        }
    }

    /// The largest first. Those that show "–" follow by the memory they hold, or are left out.
    func largest(_ all: [AppUsage], gpu: Double?, count: Int, includesIdle: Bool = false) -> [AppUsage] {
        let ranked = all.map { (usage: $0, value: text($0, gpu: gpu) == "–" ? 0 : value($0)) }.filter { includesIdle || $0.value > 0 }
        return ranked.sorted { ($0.value, $0.usage.memory, $1.usage.app.name) > ($1.value, $1.usage.memory, $0.usage.app.name) }.prefix(count).map(\.usage)
    }
}

private struct AppName: View {
    let usage: AppUsage

    var body: some View {
        UsageIcon(app: usage.app, size: 18)
        Text(usage.busiest.map { "\(usage.app.name) (\($0))" } ?? usage.app.name).lineLimit(1).truncationMode(.middle)
    }
}

private extension View {
    /// What can be done about an app, from wherever it is listed.
    func appMenu(_ app: AppIdentity) -> some View {
        contextMenu {
            if app.isApp {
                Button(String(localized: "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: app.id)]) }
            }
            if let running = InsightModel.quittable(app) {
                // Asks the app to quit, so it can still save.
                Button(String(localized: "Quit \(app.name)")) { running.terminate() }
            }
        }
    }
}

/// Every app that matters right now with all it uses, sorted by the column the owner picks.
struct AppTable: View {
    let context: AppContext
    @State private var picked: UsageColumn?

    private static let columnWidth: CGFloat = 74

    var body: some View {
        let insight = context.insight
        let hasWatts = insight.usage.contains { $0.watts != nil }
        let columns = UsageColumn.allCases.filter { ($0 != .power || hasWatts) && ($0 != .gpu || context.store.availability.hasGPU) }
        let sorted = picked.flatMap { columns.contains($0) ? $0 : nil } ?? (hasWatts ? .power : .cpu)
        let gpu = context.store.gpu.current?.device
        let rows = sorted.largest(insight.usage, gpu: gpu, count: 10, includesIdle: true)
        Card {
            HStack(spacing: 0) {
                Text("Apps").font(.headline)
                Spacer(minLength: 8)
                ForEach(columns) { header($0, isSorted: $0 == sorted) }
            }
            if rows.isEmpty {
                Text(insight.hasUsage ? String(localized: "No app uses much right now.") : String(localized: "Measuring…")).foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { usage in
                        HStack(spacing: 0) {
                            HStack(spacing: 8) { AppName(usage: usage) }
                            Spacer(minLength: 8)
                            ForEach(columns) { column in
                                Text(column.text(usage, gpu: gpu))
                                    .monospacedDigit()
                                    .foregroundStyle(column == sorted ? .primary : .secondary)
                                    .frame(width: Self.columnWidth, alignment: .trailing)
                            }
                        }
                        .frame(height: 26)
                        .contentShape(Rectangle())
                        .appMenu(usage.app)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(usage.app.name)
                        .accessibilityValue(columns.map { "\($0.title) \($0.text(usage, gpu: gpu))" }.joined(separator: ", "))
                    }
                }
                // Apps glide to their new places when the order changes.
                .motion(Motion.layout, value: rows.map(\.id))
            }
            Text("Averages of the last 20 seconds, with all helpers of an app counted in. 100% of CPU is one full core. macOS shows the work of its own background services only to an administrator, so it is missing here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func header(_ column: UsageColumn, isSorted: Bool) -> some View {
        Button { picked = column } label: {
            HStack(spacing: 3) {
                if isSorted { Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
                Text(column.title)
            }
            .font(.caption.weight(isSorted ? .semibold : .regular))
            .foregroundStyle(isSorted ? .primary : .secondary)
            .frame(width: Self.columnWidth, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Sort by \(column.title)"))
        .accessibilityLabel(String(localized: "Sort by \(column.title)"))
        .accessibilityAddTraits(isSorted ? .isSelected : [])
    }
}

/// The largest users of one thing, for the popovers.
struct AppRanking: View {
    let context: AppContext
    let column: UsageColumn
    var count = 6

    var body: some View {
        let insight = context.insight
        let gpu = context.store.gpu.current?.device
        let rows = column.largest(insight.usage, gpu: gpu, count: count)
        let top = rows.first.map(column.value) ?? 1
        Card(padding: 12) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            VStack(spacing: 7) {
                ForEach(rows) { usage in
                    HStack(spacing: 8) {
                        AppName(usage: usage)
                        Spacer(minLength: 6)
                        CapsuleBar(fraction: column.value(usage) / max(top, .leastNonzeroMagnitude), tint: .secondary, height: 5).frame(width: 70)
                        Text(column.text(usage, gpu: gpu)).monospacedDigit().frame(width: 62, alignment: .trailing)
                    }
                    .contentShape(Rectangle())
                    .appMenu(usage.app)
                    .accessibilityElement(children: .combine)
                }
                if rows.isEmpty {
                    Text(insight.hasUsage ? String(localized: "No app uses much right now.") : String(localized: "Measuring…"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // Always the height of a full list, so nothing below jumps when an app joins or leaves.
            .frame(minHeight: CGFloat(count) * 18 + CGFloat(count - 1) * 7, alignment: .top)
            .motion(Motion.layout, value: rows.map(\.id))
        }
    }

    private var title: String {
        switch column {
        case .cpu: String(localized: "Using the processor the most")
        case .gpu: String(localized: "Using the graphics the most")
        case .memory: String(localized: "Using the most memory")
        case .power: String(localized: "Using the most power")
        }
    }
}
