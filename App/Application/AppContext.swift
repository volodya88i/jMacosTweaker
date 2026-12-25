import Core
import Foundation
import Observation
import SwiftUI

/// Raw values are kept from earlier versions, because snapshot file names and saved state use them.
enum WindowSection: String, CaseIterable, Identifiable {
    case dashboard, fans, sensors, performance, battery, scenarios, tweaks, widgets, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dashboard: String(localized: "Overview")
        case .fans: String(localized: "Fans")
        case .sensors: String(localized: "Sensors")
        case .performance: String(localized: "Performance")
        case .battery: String(localized: "Battery")
        case .scenarios: String(localized: "Scenarios")
        case .tweaks: String(localized: "Tweaks")
        case .widgets: String(localized: "Menu Bar")
        case .settings: String(localized: "Settings")
        }
    }

    var symbol: String {
        switch self {
        case .dashboard: "gauge.with.dots.needle.67percent"
        case .fans: "fan.fill"
        case .sensors: "thermometer.medium"
        case .performance: "cpu.fill"
        case .battery: "battery.75percent"
        case .scenarios: "arrow.triangle.branch"
        case .tweaks: "wand.and.stars"
        case .widgets: "menubar.rectangle"
        case .settings: "gearshape.fill"
        }
    }

    /// Icon tile color in the sidebar, in the manner of System Settings.
    var tint: Color {
        switch self {
        case .dashboard: .blue
        case .fans: .cyan
        case .sensors: .red
        case .performance: .orange
        case .battery: .green
        case .scenarios: .purple
        case .tweaks: .pink
        case .widgets: .indigo
        case .settings: .gray
        }
    }

    /// Sidebar groups: what the Mac is doing, what can be changed, and the app itself.
    static let monitoring: [WindowSection] = [.dashboard, .sensors, .performance, .battery]
    static let control: [WindowSection] = [.fans, .scenarios, .tweaks]
    static let app: [WindowSection] = [.widgets, .settings]
    /// As the sidebar lists them.
    static let inOrder = monitoring + control + app
}

/// What views need from the app. Holds references only, so it never causes redraws itself.
@MainActor
@Observable
final class AppContext {
    let settings: AppSettings
    let store: MonitorStore
    let control: ControlModel
    let updates: UpdateChecker
    let tweaks: TweaksModel
    let scenarios: ScenarioModel
    let insight: InsightModel
    var section = WindowSection.dashboard {
        didSet {
            guard section != oldValue, let new = WindowSection.inOrder.firstIndex(of: section), let old = WindowSection.inOrder.firstIndex(of: oldValue) else { return }
            comesFromBelow = new > old
        }
    }
    /// A page further down in the sidebar comes in from below, one further up from above.
    @ObservationIgnored private(set) var comesFromBelow = true
    var sidebar: SidebarState
    var modulesHiddenByMenuBar: [Module] = []
    @ObservationIgnored var openWindow: (WindowSection) -> Void = { _ in }
    @ObservationIgnored var toggleSidebar: () -> Void = {}
    @ObservationIgnored var closePanel: () -> Void = {}

    init(settings: AppSettings, store: MonitorStore, control: ControlModel, updates: UpdateChecker, tweaks: TweaksModel, scenarios: ScenarioModel, insight: InsightModel) {
        self.settings = settings
        sidebar = SidebarState(isHiddenByUser: settings.hidesSidebar)
        self.store = store
        self.control = control
        self.updates = updates
        self.tweaks = tweaks
        self.scenarios = scenarios
        self.insight = insight
    }

    var engine: SamplingEngine { store.engine }
    var unit: TemperatureUnit { settings.stored.temperatureUnit }
    var surfaces: Surfaces? { settings.stored.appearance == .darker ? .darker : nil }
    var dataTint: Color { Tokens.accent(settings.stored.accent) }

    /// What the app is doing right now, for the status line.
    func statusDetails() -> [String] {
        let names = scenarios.active.map(\.name).joined(separator: ", ")
        return (names.isEmpty ? [] : [String(localized: "Scenario \(names)")]) + control.statusDetails()
    }

    /// Sections that exist on this Mac. A Mac without fans or a battery has no page for them.
    func isAvailable(_ section: WindowSection) -> Bool {
        switch section {
        case .fans: store.availability.hasFans
        case .battery: store.availability.hasBattery
        default: true
        }
    }
}
