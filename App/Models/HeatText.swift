import Core
import Foundation

/// The answer to "why is my Mac hot?" in words. The same sentence appears in the window, the popover and alerts.
enum HeatText {
    /// `fanMode` is what the owner or a scenario set the fans to, for the one case where they are loud by choice.
    static func title(_ answer: HeatAnswer, fanMode: String = "") -> String {
        switch answer.cause {
        case .none:
            return answer.level == .calm ? String(localized: "All quiet") : String(localized: "Busy")
        case .measuring:
            switch answer.level {
            case .calm, .busy: return String(localized: "Busy")
            case .warm: return String(localized: "Warm")
            case .hot: return String(localized: "Hot")
            }
        case .fansByChoice:
            return fanMode.isEmpty ? String(localized: "Loud because the fans run faster than macOS asks") : String(localized: "Loud because fans are set to \(fanMode)")
        case .unclear:
            switch answer.level {
            case .calm, .busy: return String(localized: "Busy")
            case .warm: return String(localized: "Warm, and no single app stands out")
            case .hot: return String(localized: "Hot, and no single app stands out")
            }
        case .app(let app):
            return because(answer.level, of: app.name, busy: String(localized: "\(app.name) is busy"))
        case .apps(let first, let second):
            let both = String(localized: "\(first.name) and \(second.name)")
            return because(answer.level, of: both, busy: String(localized: "\(both) are busy"))
        case .charging:
            switch answer.level {
            case .calm, .busy: return String(localized: "Charging")
            case .warm: return String(localized: "Warm because it is charging")
            case .hot: return String(localized: "Hot because it is charging")
            }
        case .system(.throttling):
            return String(localized: "macOS is slowing down to cool off")
        case .system(let task):
            let what = work(task)
            switch answer.level {
            case .calm, .busy: return String(localized: "macOS is \(what)")
            case .warm: return String(localized: "Warm because macOS is \(what)")
            case .hot: return String(localized: "Hot because macOS is \(what)")
            }
        case .systemProcess(let name):
            return because(answer.level, of: name, busy: String(localized: "\(name) is busy"))
        }
    }

    static func reason(_ answer: HeatAnswer, unit: TemperatureUnit) -> String {
        let temperature = answer.hottest.map { Format.temperature($0, unit: unit) }
        let fans = answer.fanRPM.map { $0 < 1 ? String(localized: "fans stopped") : String(localized: "fans at \(Format.rpm($0)) rpm") }
        func list(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: ", ") }
        switch answer.cause {
        case .none, .fansByChoice:
            return list(temperature, fans)
        case .measuring:
            return String(localized: "Measuring which app it is…")
        case .unclear:
            let whole = answer.watts.map { String(localized: "\(watts($0)) in total") }
            return list(answer.level <= .busy ? String(localized: "No app stands out") : nil, whole, temperature, fans)
        case .charging:
            return list(answer.watts.map { String(localized: "\(watts($0)) go into the battery") }, temperature)
        case .system(let task):
            if task.endsByItself { return list(String(localized: "Ends by itself"), temperature, fans) }
            return list(temperature, fans)
        case .app, .systemProcess, .apps:
            var used = answer.watts.map(watts) ?? answer.cores.map(cores)
            if case .apps = answer.cause { used = used.map { String(localized: "\($0) together") } }
            if answer.duration >= 60, let amount = used { used = String(localized: "\(amount) for \(Format.duration(minutes: Int(answer.duration / 60)))") }
            let detail = answer.detail.map { String(localized: "mostly \($0)") }
            if answer.level == .busy { return list(used, detail, temperature, fans) }
            return list(used, detail, fans ?? temperature)
        }
    }

    /// Tenths matter for a small consumer, not for a large one.
    static func watts(_ value: Double) -> String {
        Format.decimal(value < 9.95 ? "%.1f W" : "%.0f W", value)
    }

    static func cores(_ value: Double) -> String {
        String(localized: "\(Format.decimal("%.1f", value)) CPU cores")
    }

    static func wattHours(_ value: Double) -> String {
        Format.decimal(value < 9.95 ? "%.1f Wh" : "%.0f Wh", value)
    }

    private static func because(_ level: HeatLevel, of name: String, busy: String) -> String {
        switch level {
        case .calm, .busy: busy
        case .warm: String(localized: "Warm because of \(name)")
        case .hot: String(localized: "Hot because of \(name)")
        }
    }

    /// Completes "macOS is …".
    private static func work(_ task: SystemTask) -> String {
        switch task {
        case .indexing: String(localized: "indexing files")
        case .photos: String(localized: "going through your photos")
        case .backup: String(localized: "making a backup")
        case .update: String(localized: "preparing an update")
        case .security: String(localized: "running a security check")
        case .cloud: String(localized: "syncing files")
        case .screen: String(localized: "busy drawing the screen")
        case .throttling: String(localized: "slowing down to cool off")
        }
    }
}
