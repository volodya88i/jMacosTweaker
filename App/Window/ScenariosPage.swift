import AppKit
import Core
import Shared
import SwiftUI

/// Scenarios in the order that decides which one wins, or examples to start from while there are none.
struct ScenariosPage: View {
    let context: AppContext
    @State private var editing: Scenario?

    private var model: ScenarioModel { context.scenarios }
    private var scenarios: [Scenario] { context.settings.stored.scenarios }

    var body: some View {
        PageScroll {
            HStack(alignment: .top, spacing: 16) {
                Text("Settings that switch by themselves while something is true, such as an app being open. Your own settings are not changed and come back when it ends.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                newMenu
            }
            if let error = model.energyError {
                Card { InlineNotice(text: String(localized: "Energy mode: \(error)"), level: .warning) }
            }
            if needsHelper {
                NoticeCard(symbol: "lock.fill", title: String(localized: "Fans and energy modes need the helper"),
                           text: String(localized: "Without it, scenarios can only keep the Mac awake.")) {
                    Button(String(localized: "Open Settings")) { context.section = .settings }
                }
            }
            if scenarios.isEmpty {
                SectionTitle(String(localized: "Start with an example"))
                EvenGrid(minimum: 220) {
                    ForEach(templates) { template in
                        TemplateCard(template: template) { editing = template.scenario }
                    }
                }
            } else {
                ForEach(scenarios) { scenario in
                    ScenarioCard(context: context, scenario: scenario, isActive: model.active.contains { $0.id == scenario.id }) {
                        editing = scenario
                    } move: {
                        move(scenario, by: $0)
                    } delete: {
                        delete(scenario)
                    }
                }
                if scenarios.count > 1 {
                    Text("If two active scenarios want the same setting, the upper one decides.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text("Scenarios work while Gliese runs. Anything you change by hand meanwhile counts until the scenario ends.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(item: $editing) { scenario in
            ScenarioEditor(context: context, scenario: scenario, isNew: !scenarios.contains { $0.id == scenario.id }, save: save)
                .pageSurface()
                .environment(\.surfaces, context.surfaces)
        }
        .task { await context.tweaks.refreshEnergy() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: Self.editForDebugging)) { note in
            editing = scenarios.first { $0.id == note.object as? UUID }
        }
        #endif
    }

    #if DEBUG
    /// Opens the editor of the scenario with this identifier, or closes it.
    static let editForDebugging = Notification.Name("ScenariosPage.edit")
    #endif

    private var needsHelper: Bool {
        context.control.needsHelperInstall && context.control.fanBlockReason != nil && scenarios.contains { $0.isOn && ($0.then.fan != nil || $0.then.energy != nil) }
    }

    private var newMenu: some View {
        Menu {
            Button(String(localized: "Empty Scenario")) { editing = Scenario(name: "") }
            Divider()
            ForEach(templates) { template in
                Button(template.scenario.name) { editing = template.scenario }
            }
        } label: {
            Label(String(localized: "New Scenario"), systemImage: "plus")
        }
        .fixedSize()
    }

    private var templates: [ScenarioTemplate] {
        ScenarioTemplate.all(hasFans: context.isAvailable(.fans), hasBattery: context.isAvailable(.battery))
    }

    // MARK: Changes

    private func save(_ scenario: Scenario) {
        if let index = scenarios.firstIndex(where: { $0.id == scenario.id }) {
            context.settings.stored.scenarios[index] = scenario
        } else {
            withMotion(Motion.layout) { context.settings.stored.scenarios.append(scenario) }
        }
    }

    private func delete(_ scenario: Scenario) {
        withMotion(Motion.layout) { context.settings.stored.scenarios.removeAll { $0.id == scenario.id } }
    }

    private func move(_ scenario: Scenario, by offset: Int) {
        guard let index = scenarios.firstIndex(where: { $0.id == scenario.id }), scenarios.indices.contains(index + offset) else { return }
        withMotion(Motion.layout) { context.settings.stored.scenarios.swapAt(index, index + offset) }
    }
}

// MARK: Examples

private struct ScenarioTemplate: Identifiable {
    let symbol: String
    let tint: Color
    let detail: String
    let scenario: Scenario

    var id: String { scenario.name }

    static func all(hasFans: Bool, hasBattery: Bool) -> [ScenarioTemplate] {
        func make(_ name: String, _ change: (inout Scenario) -> Void) -> Scenario {
            var result = Scenario(name: name)
            change(&result)
            return result
        }
        var result = [
            ScenarioTemplate(
                symbol: "film", tint: .blue, detail: String(localized: "While an app you choose is open, the Mac stays awake and well cooled."),
                scenario: make(String(localized: "Heavy Work")) {
                    $0.then.awake = .system
                    if hasFans { $0.then.fan = .fixed(percent: 60) }
                }
            ),
            ScenarioTemplate(
                symbol: "moon.fill", tint: .indigo, detail: String(localized: "From 22:00 to 7:00 the Mac runs slower, cooler and quieter."),
                scenario: make(String(localized: "Quiet Night")) {
                    $0.when.hours = ScenarioHours(start: 22 * 60, end: 7 * 60)
                    $0.then.energy = .lowPower
                    if hasFans { $0.then.fan = .auto }
                }
            ),
            ScenarioTemplate(
                symbol: "display", tint: .teal, detail: String(localized: "With an external display connected, the screens stay on."),
                scenario: make(String(localized: "At the Desk")) {
                    $0.when.externalDisplay = true
                    $0.then.awake = .display
                }
            )
        ]
        if hasBattery {
            result.insert(ScenarioTemplate(
                symbol: "battery.50percent", tint: .green, detail: String(localized: "Without the adapter, macOS saves energy in Low Power Mode."),
                scenario: make(String(localized: "On the Go")) {
                    $0.when.power = .battery
                    $0.then.energy = .lowPower
                }
            ), at: 2)
        }
        return result
    }
}

private struct TemplateCard: View {
    let template: ScenarioTemplate
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SettingsIcon(symbol: template.symbol, color: template.tint, size: 26)
                    Spacer()
                    Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(.tertiary)
                }
                Text(template.scenario.name).font(.headline)
                Text(template.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Tokens.Size.cardPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .cardSurface()
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Size.cardRadius))
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .combine)
    }
}

// MARK: One scenario

private struct ScenarioCard: View {
    let context: AppContext
    let scenario: Scenario
    let isActive: Bool
    let edit: () -> Void
    let move: (Int) -> Void
    let delete: () -> Void

    var body: some View {
        let all = context.settings.stored.scenarios
        Card {
            HStack(spacing: 12) {
                Button(action: edit) {
                    HStack(spacing: 12) {
                        ScenarioIcon(scenario: scenario).modifier(Hop(when: isActive))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(scenario.name).font(.headline).lineLimit(1)
                                if isActive { StatusBadge(text: String(localized: "Active"), color: .green) }
                            }
                            line("eye", scenario.when.summary)
                            line("arrow.right", scenario.then.summary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(String(localized: "Edits the scenario"))
                Toggle(scenario.name, isOn: Binding(get: { scenario.isOn }, set: { value in
                    guard let index = all.firstIndex(where: { $0.id == scenario.id }) else { return }
                    context.settings.stored.scenarios[index].isOn = value
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                Menu {
                    Button(String(localized: "Edit…"), action: edit)
                    if all.count > 1 {
                        Divider()
                        Button(String(localized: "Move Up")) { move(-1) }.disabled(all.first?.id == scenario.id)
                        Button(String(localized: "Move Down")) { move(1) }.disabled(all.last?.id == scenario.id)
                    }
                    Divider()
                    Button(String(localized: "Delete"), role: .destructive, action: delete)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(String(localized: "More for \(scenario.name)"))
            }
            ForEach(problems, id: \.self) { InlineNotice(text: $0, level: .warning) }
        }
        .motion(Motion.layout, value: isActive)
        .motion(Motion.layout, value: scenario.isOn)
    }

    /// Why a part of it cannot work right now.
    private var problems: [String] {
        guard scenario.isOn else { return [] }
        var result: [String] = []
        if scenario.then.fan != nil, context.control.helper.state == .running, let reason = context.control.fanBlockReason {
            result.append(reason)
        }
        if case let .curve(name) = scenario.then.fan, !context.control.hasSavedCurve(named: name) {
            result.append(String(localized: "The saved curve “\(name)” is gone, so the fans are left as they are."))
        }
        return result
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol).imageScale(.small).frame(width: 14)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// The app it waits for, or a symbol for its first condition.
private struct ScenarioIcon: View {
    let scenario: Scenario

    var body: some View {
        Group {
            if let app = scenario.when.apps.first {
                AppIcon(id: app.id, size: 34)
            } else {
                SettingsIcon(symbol: symbol.0, color: symbol.1, size: 30)
            }
        }
        .frame(width: 34)
        .opacity(scenario.isOn ? 1 : 0.5)
    }

    private var symbol: (String, Color) {
        if scenario.when.hours != nil { return ("clock.fill", .indigo) }
        if scenario.when.power != nil { return (scenario.when.power == .battery ? "battery.50percent" : "powerplug.fill", .green) }
        return ("display", .teal)
    }
}

private struct AppIcon: View {
    let id: String
    let size: CGFloat

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: size, height: size)
        } else {
            Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary).frame(width: size * 0.8, height: size * 0.8)
        }
    }
}

// MARK: Editor

private struct ScenarioEditor: View {
    let context: AppContext
    @State var scenario: Scenario
    let isNew: Bool
    let save: (Scenario) -> Void
    @Environment(\.dismiss) private var dismiss

    private var name: String { scenario.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hasFixedSpeed: Bool { if case .fixed = scenario.then.fan { true } else { false } }

    /// What is missing before it can be saved.
    private var hint: String? {
        if name.isEmpty { return String(localized: "Give it a name.") }
        if scenario.when.isEmpty { return String(localized: "Choose when it applies.") }
        if scenario.when.hours?.days.isEmpty == true { return String(localized: "Choose at least one day.") }
        if scenario.then.isEmpty { return String(localized: "Choose what it changes.") }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section { TextField(String(localized: "Name"), text: $scenario.name, prompt: Text("Video editing")) }
                Section {
                    AppRows(when: $scenario.when)
                    if context.isAvailable(.battery) {
                        Picker(String(localized: "Power"), selection: $scenario.when.power) {
                            Text("Any").tag(PowerSource?.none)
                            Text("On adapter").tag(PowerSource?.some(.adapter))
                            Text("On battery").tag(PowerSource?.some(.battery))
                        }
                    }
                    Picker(String(localized: "External display"), selection: $scenario.when.externalDisplay) {
                        Text("Any").tag(Bool?.none)
                        Text("Connected").tag(Bool?.some(true))
                        Text("Not connected").tag(Bool?.some(false))
                    }
                    HoursRows(hours: $scenario.when.hours)
                } header: {
                    Text("While all of this is true")
                }
                Section {
                    if context.isAvailable(.fans) { fans }
                    Picker(String(localized: "Sleep"), selection: $scenario.then.awake) {
                        Text("Leave as it is").tag(ScenarioAwake?.none)
                        Text("Keep the Mac awake").tag(ScenarioAwake?.some(.system))
                        Text("Keep the display on too").tag(ScenarioAwake?.some(.display))
                    }
                    if context.tweaks.energy.isSupported || scenario.then.energy != nil {
                        Picker(String(localized: "Energy mode"), selection: $scenario.then.energy) {
                            Text("Leave as it is").tag(EnergyMode?.none)
                            ForEach(EnergyMode.allCases.filter { $0 != .highPower || context.tweaks.energy.supportsHighPower }, id: \.self) {
                                Text($0.title).tag(EnergyMode?.some($0))
                            }
                        }
                    }
                } header: {
                    Text("Do this")
                } footer: {
                    Text("Overheat protection works in every scenario.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .motion(Motion.layout, value: [scenario.when.hours != nil, scenario.when.apps.isEmpty, hasFixedSpeed])
            .motion(Motion.layout, value: scenario.when.apps.map(\.id))
            Divider()
            HStack(spacing: 10) {
                if let hint { Text(hint).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button(String(localized: "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? String(localized: "Add") : String(localized: "Save")) {
                    scenario.name = name
                    save(scenario)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(hint != nil)
            }
            .padding(16)
        }
        .frame(width: 480, height: 560)
    }

    @ViewBuilder private var fans: some View {
        let curves = context.settings.stored.fan.saved.map(\.name)
        Picker(String(localized: "Fans"), selection: Binding(get: { scenario.then.fan.map(FanChoice.init) }, set: { choice in
            scenario.then.fan = choice?.fan(keeping: scenario.then.fan)
        })) {
            Text("Leave as they are").tag(FanChoice?.none)
            Text(FanPreset.system.title).tag(FanChoice?.some(.auto))
            Text(FanPreset.constant.title).tag(FanChoice?.some(.fixed))
            Text(FanPreset.maximum.title).tag(FanChoice?.some(.maximum))
            // One that was deleted stays listed while it is selected, so the picker is not empty.
            if case let .curve(name) = scenario.then.fan, !curves.contains(name) {
                Text(String(localized: "\(name) (deleted)")).tag(FanChoice?.some(.curve(name)))
            }
            if !curves.isEmpty {
                Section(String(localized: "Saved curves")) {
                    ForEach(curves, id: \.self) { Text($0).tag(FanChoice?.some(.curve($0))) }
                }
            }
        }
        if case let .fixed(percent) = scenario.then.fan {
            LabeledContent(String(localized: "Speed")) {
                HStack {
                    Slider(value: Binding(get: { percent }, set: { scenario.then.fan = .fixed(percent: $0) }), in: 0...100, step: 5)
                        .accessibilityLabel(String(localized: "Fixed fan speed"))
                    Text("\(Int(percent))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
                }
            }
        }
    }
}

/// A fan setting without its speed, because every value of the speed would be another entry of the picker.
private enum FanChoice: Hashable {
    case auto, fixed, maximum
    case curve(String)

    init(_ fan: ScenarioFan) {
        switch fan {
        case .auto: self = .auto
        case .fixed: self = .fixed
        case .maximum: self = .maximum
        case let .curve(name): self = .curve(name)
        }
    }

    func fan(keeping old: ScenarioFan?) -> ScenarioFan {
        switch self {
        case .auto: .auto
        case .maximum: .maximum
        case let .curve(name): .curve(name: name)
        case .fixed: if case .fixed = old, let old { old } else { .fixed(percent: 50) }
        }
    }
}

private struct AppRows: View {
    @Binding var when: ScenarioConditions

    /// Open apps that are not chosen yet.
    private var candidates: [ScenarioApp] {
        let taken = Set(when.apps.map(\.id))
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap { app in app.bundleIdentifier.map { ScenarioApp(id: $0, name: app.localizedName ?? $0) } }
            .filter { !taken.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        LabeledContent(when.apps.count > 1 ? String(localized: "One of these apps") : String(localized: "App")) {
            Menu(String(localized: "Add App")) {
                ForEach(candidates) { app in
                    Button(app.name) { add(app) }
                }
                Divider()
                Button(String(localized: "Other…"), action: choose)
            }
            .fixedSize()
        }
        ForEach(when.apps) { app in
            HStack(spacing: 8) {
                AppIcon(id: app.id, size: 20)
                Text(app.name)
                Spacer()
                Button {
                    when.apps.removeAll { $0.id == app.id }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel(String(localized: "Remove \(app.name)"))
            }
        }
        if !when.apps.isEmpty {
            Picker(String(localized: "Applies while it is"), selection: $when.inFront) {
                Text("Open").tag(false)
                Text("In front").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }

    private func add(_ app: ScenarioApp) {
        if !when.apps.contains(where: { $0.id == app.id }) { when.apps.append(app) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier else { continue }
            add(ScenarioApp(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")))
        }
    }
}

private struct HoursRows: View {
    @Binding var hours: ScenarioHours?

    var body: some View {
        Toggle(String(localized: "Only at certain hours"), isOn: Binding(get: { hours != nil }, set: {
            hours = $0 ? ScenarioHours(start: 9 * 60, end: 18 * 60) : nil
        }))
        if let value = hours {
            LabeledContent(String(localized: "From")) {
                HStack {
                    time(\.start)
                    Text(value.end <= value.start ? String(localized: "to, on the next day,") : String(localized: "to")).foregroundStyle(.secondary)
                    time(\.end)
                }
            }
            LabeledContent(String(localized: "Days")) {
                HStack(spacing: 4) {
                    ForEach(ScenarioHours.weekdays, id: \.self) { day in dayButton(day, isOn: value.days.contains(day)) }
                }
            }
        }
    }

    private func dayButton(_ day: Int, isOn: Bool) -> some View {
        Button {
            if isOn { hours?.days.remove(day) } else { hours?.days.insert(day) }
        } label: {
            Text(Calendar.current.veryShortStandaloneWeekdaySymbols[day - 1])
                .font(.caption.weight(.semibold))
                .frame(width: 24, height: 24)
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .background(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Calendar.current.standaloneWeekdaySymbols[day - 1])
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func time(_ path: WritableKeyPath<ScenarioHours, Int>) -> some View {
        DatePicker("", selection: Binding(
            get: { ScenarioHours.date(minutes: hours?[keyPath: path] ?? 0) },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                hours?[keyPath: path] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        ), displayedComponents: .hourAndMinute)
        .labelsHidden()
        .fixedSize()
    }
}

// MARK: In words

private extension ScenarioHours {
    /// In the order the user's calendar shows them.
    static var weekdays: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }

    /// On a day without a change of the clocks, so every time of day exists.
    static func date(minutes: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 10, hour: minutes / 60, minute: minutes % 60)) ?? Date()
    }

    var summary: String {
        func time(_ minutes: Int) -> String { Self.date(minutes: minutes).formatted(date: .omitted, time: .shortened) }
        if start == end, days == Self.everyDay { return String(localized: "All day") }
        let range = "\(time(start))–\(time(end))"
        if days == Self.everyDay { return range }
        if days == [2, 3, 4, 5, 6] { return String(localized: "\(range) on weekdays") }
        if days == [1, 7] { return String(localized: "\(range) on weekends") }
        let names = Self.weekdays.filter(days.contains).map { Calendar.current.shortStandaloneWeekdaySymbols[$0 - 1] }
        return "\(range) \(names.joined(separator: ", "))"
    }
}

private extension ScenarioConditions {
    var summary: String {
        var parts: [String] = []
        if !apps.isEmpty {
            let names = apps.map(\.name).formatted(.list(type: .or))
            parts.append(inFront ? String(localized: "\(names) in front") : String(localized: "\(names) open"))
        }
        if let power { parts.append(power == .battery ? String(localized: "On battery") : String(localized: "On adapter")) }
        if let externalDisplay {
            parts.append(externalDisplay ? String(localized: "External display connected") : String(localized: "No external display"))
        }
        if let hours { parts.append(hours.summary) }
        return parts.joined(separator: " · ")
    }
}

private extension ScenarioActions {
    var summary: String {
        var parts: [String] = []
        if let fan { parts.append(String(localized: "Fans \(fan.title)")) }
        if let awake { parts.append(awake == .display ? String(localized: "Display stays on") : String(localized: "Mac stays awake")) }
        if let energy { parts.append(String(localized: "Energy mode \(energy.title)")) }
        return parts.joined(separator: " · ")
    }
}

// MARK: Notes elsewhere

/// Beside a setting that a scenario decides right now, with the way to take it back.
struct ScenarioNote: View {
    let model: ScenarioModel
    let setting: ScenarioSetting

    var body: some View {
        if let name = model.name(for: setting) {
            HStack(spacing: 8) {
                Label {
                    Text("Set by the scenario “\(name)”").lineLimit(2)
                } icon: {
                    Image(systemName: WindowSection.scenarios.symbol)
                }
                .foregroundStyle(WindowSection.scenarios.tint)
                Spacer(minLength: 4)
                Button(String(localized: "Use My Setting")) { model.takeOver(setting) }
                    .controlSize(.small)
                    .help(String(localized: "Your own setting counts until the scenario ends"))
            }
            .font(.callout)
        }
    }
}
