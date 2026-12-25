import Core
import SwiftUI

/// Overview: one sentence that says how the Mac is and why, then the fans, the four load figures, temperatures and battery.
/// What happened before comes last, with who used the most energy.
struct DashboardPage: View {
    let context: AppContext

    private var store: MonitorStore { context.store }

    private var sources: Set<SampleSource> {
        var result: Set<SampleSource> = [.cpu, .memory, .temperatureSummary]
        if store.availability.hasGPU { result.insert(.gpu) }
        if store.availability.hasFans { result.insert(.fans) }
        if store.availability.hasBattery { result.insert(.battery) }
        if store.availability.hasPower { result.insert(.power) }
        return result
    }

    var body: some View {
        PageScroll {
            AnswerCard(context: context)
            if store.availability.hasFans {
                PageLink(context: context, to: .fans) {
                    Card {
                        CardHeader(symbol: "fan.fill", title: String(localized: "Fans"), tint: Module.fans.tint) {
                            Text(context.control.helper.status?.fansUnderControl.isEmpty == false
                                 ? context.control.sharedFanTitle ?? String(localized: "Set per fan")
                                 : context.control.fansAutoUntil.map { String(localized: "Auto up to \(Format.temperature($0, unit: context.unit))") }
                                    ?? String(localized: "Auto"))
                        }
                        FansGrid(context: context)
                    }
                }
            }
            EvenGrid(minimum: 170) {
                PageLink(context: context, to: .performance) { CPUTile(model: store.cpu) }
                if store.availability.hasGPU {
                    PageLink(context: context, to: .performance) { GPUTile(model: store.gpu, celsius: store.sensors.summary?.gpu, unit: context.unit) }
                }
                PageLink(context: context, to: .performance) { MemoryTile(model: store.memory) }
                if store.availability.hasBattery {
                    PageLink(context: context, to: .battery) { PowerTile(model: store.battery) }
                } else if store.availability.hasPower {
                    PowerTile(model: store.battery)
                }
            }
            EvenGrid(minimum: 220) {
                TemperatureCard(context: context)
                if store.availability.hasBattery { PageLink(context: context, to: .battery) { BatteryCard(context: context) } }
            }
            HistorySection(context: context)
        }
        .sampling(sources, every: 2, engine: store.engine)
        .sampling([.apps], every: 4, engine: store.engine)
    }
}

/// A card that opens its page. A soft edge under the pointer says so.
private struct PageLink<Content: View>: View {
    let context: AppContext
    let page: WindowSection
    let content: Content
    @State private var isHovered = false

    init(context: AppContext, to page: WindowSection, @ViewBuilder content: () -> Content) {
        self.context = context
        self.page = page
        self.content = content()
    }

    var body: some View {
        Button { context.section = page } label: {
            content
                .overlay {
                    RoundedRectangle(cornerRadius: Tokens.Size.cardRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(isHovered ? 0.16 : 0))
                        .motion(Motion.touch, value: isHovered)
                }
                .contentShape(.rect(cornerRadius: Tokens.Size.cardRadius))
        }
        .buttonStyle(CardButtonStyle())
        .onHover { isHovered = $0 }
        .help(String(localized: "Open \(page.title)"))
    }
}

private struct CPUTile: View {
    let model: CPUModel

    var body: some View {
        let current = model.current
        MetricTile(
            module: .cpu,
            value: wholePercent(current?.usage),
            detail: current.map { String(localized: "\(Int(($0.user * 100).rounded()))% user · \(Int(($0.system * 100).rounded()))% system") } ?? " ",
            history: model.history,
            accessibility: String(localized: "CPU load \(wholePercent(current?.usage)) percent")
        )
    }
}

private struct GPUTile: View {
    let model: GPUModel
    let celsius: Double?
    let unit: TemperatureUnit

    var body: some View {
        let current = model.current
        MetricTile(
            module: .gpu,
            value: wholePercent(current?.device),
            // A GPU without work is switched off, and its sensors with it.
            detail: celsius.map { Format.temperature($0, unit: unit) } ?? (current.map { $0.device < 0.02 } == true ? String(localized: "Resting") : " "),
            history: model.history,
            accessibility: String(localized: "GPU load \(wholePercent(current?.device)) percent")
        )
    }
}

private struct MemoryTile: View {
    let model: MemoryModel

    var body: some View {
        let current = model.current
        let level: ValueLevel = switch current?.pressure {
        case .warning: .warning
        case .critical: .critical
        default: .normal
        }
        MetricTile(
            module: .memory,
            value: wholePercent(current?.usage),
            detail: current.map { String(localized: "\(Format.gigabytes($0.used)) of \(Format.gigabytes($0.total)) GB · \($0.pressure.title)") } ?? " ",
            history: model.history,
            level: level,
            accessibility: String(localized: "Memory use \(wholePercent(current?.usage)) percent, pressure \(current?.pressure.title ?? "")")
        )
    }
}

struct PowerTile: View {
    let model: BatteryModel

    var body: some View {
        let watts = model.flow?.systemWatts
        MetricTile(
            module: .power,
            value: watts.map { Format.decimal("%.1f", $0) } ?? "–",
            unit: "W",
            detail: model.flow == .notPublished ? String(localized: "This Mac does not report it.") : String(localized: "Whole Mac"),
            history: model.powerHistory,
            maximum: nil,
            accessibility: String(localized: "System power \(Format.watts(watts))")
        )
    }
}
