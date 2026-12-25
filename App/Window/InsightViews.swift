import AppKit
import Core
import Shared
import SwiftUI

/// Icons of apps, looked up once. Tools and parts of macOS have none and get a symbol.
@MainActor
enum AppIcons {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(_ app: AppIdentity) -> NSImage? {
        guard app.isApp else { return nil }
        if let known = cache.object(forKey: app.id as NSString) { return known }
        guard FileManager.default.fileExists(atPath: app.id) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: app.id)
        cache.setObject(icon, forKey: app.id as NSString)
        return icon
    }

    static func symbol(_ app: AppIdentity) -> String {
        app.isSystem ? "gearshape.2.fill" : app.isApp ? "app.fill" : "terminal.fill"
    }
}

struct UsageIcon: View {
    let app: AppIdentity
    var size: CGFloat = 20

    var body: some View {
        if let icon = AppIcons.icon(app) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: size, height: size).accessibilityHidden(true)
        } else {
            SettingsIcon(symbol: AppIcons.symbol(app), color: .gray, size: size * 0.82).frame(width: size, height: size)
        }
    }
}

/// How warm the Mac is, as an arc from 30 to 110 °C.
struct HeatArc: View {
    let celsius: Double?
    let level: HeatLevel
    var size: CGFloat = 44

    private static let range = 0.75
    @State private var isFilled = false

    var body: some View {
        let fraction = isFilled ? min(max(((celsius ?? 30) - 30) / 80, 0.02), 1) : 0.02
        let width = size * 0.11
        ZStack {
            Circle().trim(from: 0, to: Self.range).stroke(.quaternary, style: StrokeStyle(lineWidth: width, lineCap: .round))
            Circle().trim(from: 0, to: Self.range * fraction)
                .stroke(level == .hot ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary.opacity(0.75)), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        .rotationEffect(.degrees(135))
        .padding(width / 2)
        .frame(width: size, height: size)
        // Only for a change that can be seen.
        .motion(Motion.data, value: celsius.map { ($0 / 3).rounded() })
        .motion(Motion.data, value: level)
        .motion(Motion.fill, value: isFilled)
        .onAppear { isFilled = true }
        .accessibilityHidden(true)
    }
}

/// The one line everything else explains: what is going on and why.
struct AnswerText {
    let title: String
    let reason: String
    let isAlarm: Bool

    /// Low memory or battery matters more than who is busy, but not more than a hot Mac.
    @MainActor
    init(context: AppContext) {
        let answer = context.insight.answer
        let status = SystemStatus.line(store: context.store, unit: context.unit)
        if status.level != .normal, answer.level < .hot, !status.isTemperature {
            title = status.text
            reason = HeatText.reason(answer, unit: context.unit)
            isAlarm = true
            return
        }
        title = HeatText.title(answer, fanMode: context.insight.forcedFans ?? "")
        reason = HeatText.reason(answer, unit: context.unit)
        isAlarm = answer.level == .hot
    }
}

/// "Hot because of Photos", with what can be done about it.
struct AnswerCard: View {
    let context: AppContext

    var body: some View {
        let answer = context.insight.answer
        let text = AnswerText(context: context)
        let details = context.statusDetails()
        Card {
            HStack(spacing: 14) {
                HeatArc(celsius: answer.hottest, level: answer.level)
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.title).font(.title3.weight(.semibold)).lineLimit(2)
                    Text(text.reason).foregroundStyle(.secondary).lineLimit(2)
                    if !details.isEmpty {
                        Text(details.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                // Nothing needs doing on a quiet Mac.
                if answer.level > .calm || answer.cause != .none { WhatCanIDoMenu(context: context).glassButton() }
            }
        }
        .motion(Motion.layout, value: text.title)
    }
}

/// Only what works on this Mac and fits the answer. Quitting is the normal kind, so the app can ask to save.
struct WhatCanIDoMenu: View {
    let context: AppContext

    var body: some View {
        let culprits = culprits
        Menu {
            ForEach(culprits, id: \.app.id) { entry in
                Button(String(localized: "Quit \(entry.app.name)…")) { entry.running.terminate() }
            }
            if !culprits.isEmpty { Divider() }
            if let source = lowPowerSource {
                Button(String(localized: "Use Low Power Mode")) { context.tweaks.setEnergy(.lowPower, for: source) }
            } else if !ProcessInfo.processInfo.isLowPowerModeEnabled {
                Button(String(localized: "Open Battery Settings…")) { Self.open("x-apple.systempreferences:com.apple.Battery-Settings.extension") }
            }
            if context.store.availability.hasFans { Button(String(localized: "Set the Fans…")) { context.openWindow(.fans) } }
            Button(String(localized: "Set Up a Scenario…")) { context.openWindow(.scenarios) }
            Divider()
            Button(String(localized: "Open Activity Monitor")) {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
        } label: {
            Text("What Can I Do?")
        }
        .fixedSize()
    }

    private var culprits: [(app: AppIdentity, running: NSRunningApplication)] {
        let named: [AppIdentity] = switch context.insight.answer.cause {
        case .app(let app): [app]
        case .apps(let first, let second): [first, second]
        default: []
        }
        return named.compactMap { app in InsightModel.quittable(app).map { (app, $0) } }
    }

    /// The power source in use, if the app can set its energy mode and Low Power is not on yet.
    private var lowPowerSource: PowerSource? {
        guard context.tweaks.canSetEnergy, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        return context.store.battery.current.map { $0.externalConnected } ?? true ? .adapter : .battery
    }

    private static func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

/// The largest consumers right now.
struct PowerRanking: View {
    let context: AppContext
    var count = 3

    var body: some View {
        let insight = context.insight
        let shown = insight.apps.prefix(count)
        let hasWatts = shown.contains { $0.watts != nil }
        let top = shown.map { $0.watts ?? $0.cpu }.max() ?? 0
        let whole = max(hasWatts ? insight.totalWatts ?? 0 : 0, top, hasWatts ? 1 : 0.1)
        Card(padding: 12) {
            HStack {
                Text(hasWatts || !insight.hasUsage ? String(localized: "Using the most power") : String(localized: "Using the processor the most"))
                Spacer()
                if hasWatts, let total = insight.totalWatts { Text("\(HeatText.watts(total)) in total").monospacedDigit() }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            VStack(spacing: 7) {
                ForEach(shown) { usage in
                    HStack(spacing: 8) {
                        UsageIcon(app: usage.app, size: 18)
                        Text(usage.busiest.map { "\(usage.app.name) (\($0))" } ?? usage.app.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        CapsuleBar(fraction: (usage.watts ?? usage.cpu) / whole, tint: isCulprit(usage) ? .orange : .secondary, height: 5).frame(width: 84)
                        Text(usage.watts.map(HeatText.watts) ?? Format.percent(usage.cpu)).monospacedDigit().frame(width: 50, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                if shown.isEmpty {
                    Text(insight.hasUsage ? String(localized: "No app uses much right now.") : String(localized: "Measuring…"))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            // Always the height of a full list, so nothing below jumps when an app joins or leaves.
            .frame(minHeight: CGFloat(count) * 18 + CGFloat(count - 1) * 7, alignment: .top)
            // Apps glide past each other as their order changes.
            .motion(Motion.layout, value: shown.map(\.id))
        }
    }

    private func isCulprit(_ usage: AppUsage) -> Bool {
        let answer = context.insight.answer
        guard answer.level == .hot else { return false }
        switch answer.cause {
        case .app(let app): return app == usage.app
        case .apps(let first, let second): return first == usage.app || second == usage.app
        default: return false
        }
    }
}
