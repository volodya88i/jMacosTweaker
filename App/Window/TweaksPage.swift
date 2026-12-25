import AppKit
import Core
import Shared
import SwiftUI

/// Preferences macOS has but does not show, energy modes, and small jobs that fix common annoyances. Everything here goes
/// through the system's own tools, shows what is really set, and can be undone to exactly what was there before.
struct TweaksPage: View {
    let context: AppContext
    @State private var search = ""

    private var model: TweaksModel { context.tweaks }
    private var query: String { search.trimmingCharacters(in: .whitespaces) }

    private func matches(_ texts: String...) -> Bool {
        query.isEmpty || texts.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private func tweaks(in category: TweakCategory) -> [Tweak] {
        TweakCatalog.inCategory(category).filter { matches($0.title, $0.detail, category.title) }
    }

    private var maintenance: [MaintenanceTask] {
        MaintenanceTask.allCases.filter { matches($0.title, $0.detail, String(localized: "Maintenance")) }
    }

    private var showsTerminal: Bool {
        model.hasTouchID && matches(String(localized: "Touch ID for sudo"), String(localized: "Terminal"))
    }

    var body: some View {
        let categories = TweakCategory.allCases.map { ($0, tweaks(in: $0)) }.filter { !$0.1.isEmpty }
        PageScroll(isLazy: true) {
            TopRow(model: model, search: $search)
            if !model.waitingForLogOut.isEmpty {
                Card { InlineNotice(text: String(localized: "Some changes show after you log out and in again.")) }
            }
            if query.isEmpty {
                EvenGrid(minimum: 270) {
                    KeepAwakeCard(keepAwake: model.keepAwake, scenarios: context.scenarios)
                    if model.energy.isSupported { EnergyCard(model: model, scenarios: context.scenarios) }
                }
            }
            if query.isEmpty { EfficiencyCard(model: model.efficiency) }
            ForEach(categories, id: \.0) { category, tweaks in
                SectionTitle(category.title)
                RowGroup(items: tweaks) { TweakRow(model: model, tweak: $0) }
                if category == .dock, query.isEmpty { RowGroup(items: [0]) { _ in DockGapRow(model: model) } }
                if category == .experimental {
                    Text("macOS still reads these, but Apple does not document them. How much they change depends on the app or the screen.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if showsTerminal {
                SectionTitle(String(localized: "Terminal"))
                RowGroup(items: [0]) { _ in SudoTouchIDRow(model: model) }
            }
            if !maintenance.isEmpty {
                SectionTitle(String(localized: "Maintenance"))
                RowGroup(items: maintenance) { MaintenanceRow(model: model, task: $0) }
            }
            if query.isEmpty {
                SectionTitle(String(localized: "What usually helps more"))
                RowGroup(items: SettingsLink.all) { SettingsLinkRow(link: $0) }
                Text("There is no memory cleaner or cache wiper here on purpose. macOS frees memory by itself, and emptied caches only have to be built again, which makes a Mac slower for a while, not faster.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Pinned, so an answer is in view wherever on this long page the click was.
        .safeAreaInset(edge: .bottom) {
            if let notice = model.notice {
                HStack(alignment: .top) {
                    InlineNotice(text: notice, level: .warning)
                    Spacer(minLength: 12)
                    Button(String(localized: "OK")) { model.dismissNotice() }.controlSize(.small)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Tokens.Size.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Size.cardRadius, style: .continuous).strokeBorder(.orange.opacity(0.4)))
                .padding(.horizontal, Tokens.Size.pagePadding)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(Motion.layout, value: model.notice)
        .overlay {
            if categories.isEmpty, maintenance.isEmpty, !showsTerminal { ContentUnavailableView.search(text: query) }
        }
        .task {
            await context.control.refresh()
            await model.refresh()
        }
        // Coming back from System Settings or Terminal, where the same things can be changed.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
    }
}

private struct TopRow: View {
    let model: TweaksModel
    @Binding var search: String
    @State private var confirming = false

    var body: some View {
        let changed = model.changed.count
        HStack(spacing: 12) {
            Text("Settings macOS has but does not show. All of them can be undone.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if changed > 0 {
                Button {
                    confirming = true
                } label: {
                    Label(String(localized: "Undo \(changed) Changes"), systemImage: "arrow.uturn.backward")
                }
            }
            TextField(String(localized: "Search tweaks"), text: $search)
                .textFieldStyle(.roundedBorder)
                .frame(width: 190)
        }
        .confirmationDialog(String(localized: "Undo every tweak made here?"), isPresented: $confirming) {
            Button(String(localized: "Undo All")) { model.undoAll() }
        } message: {
            Text("Each setting goes back to what it was before you first changed it in Gliese. The Dock and the Finder may restart.")
        }
    }
}

// MARK: Rows

/// Rows on one card with inset dividers, as on the Menu Bar page.
private struct RowGroup<Item: Hashable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                if index > 0 { Divider().padding(.leading, 50) }
                row(item)
            }
        }
        .cardSurface()
    }
}

/// Icon, title and one line of explanation, with the control on the right.
private struct ActionRow<Control: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(symbol: symbol, color: tint, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 50)
    }
}

private extension TweakCategory {
    var tint: Color {
        switch self {
        case .speed: .orange
        case .dock: .indigo
        case .finder: .blue
        case .windows: .teal
        case .keyboard: .gray
        case .screenshots: .pink
        case .experimental: .purple
        }
    }
}

private extension TweakEffect {
    /// Only what the user has to do. A restart of the Dock or Finder happens by itself.
    var hint: String? {
        switch self {
        case .now, .restartsDock, .restartsFinder: nil
        case .reopenApps: String(localized: "Newly opened apps")
        case .logOut: String(localized: "After log out")
        }
    }

    var explanation: String {
        switch self {
        case .now: String(localized: "Works at once.")
        case .restartsDock: String(localized: "The Dock restarts to show it.")
        case .restartsFinder: String(localized: "The Finder restarts to show it. Open folders come back.")
        case .reopenApps: String(localized: "Apps you open from now on follow it. Apps already open do not.")
        case .logOut: String(localized: "Shows after you log out and in again.")
        }
    }
}

private struct TweakRow: View {
    let model: TweaksModel
    let tweak: Tweak
    @State private var showsCommand = false

    private var selection: TweakSelection { model.selections[tweak.id] ?? .option(0) }
    private var selected: Int { if case let .option(index) = selection { index } else { -1 } }

    var body: some View {
        ActionRow(symbol: tweak.symbol, tint: tweak.category.tint, title: tweak.title, detail: tweak.detail) {
            HStack(spacing: 10) {
                if let hint = tweak.effect.hint {
                    Text(hint).font(.caption).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                }
                Button {
                    showsCommand = true
                } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help(String(localized: "What this changes"))
                .accessibilityLabel(String(localized: "What \(tweak.title) changes"))
                .popover(isPresented: $showsCommand, arrowEdge: .bottom) { TweakInfo(model: model, tweak: tweak) }
                control
            }
        }
        .disabled(selection == .managed)
    }

    @ViewBuilder private var control: some View {
        if selection == .managed {
            StatusBadge(text: String(localized: "Managed"))
        } else if tweak.isSwitch {
            Toggle(tweak.title, isOn: Binding(get: { selected == 1 }, set: { model.choose($0 ? 1 : 0, for: tweak) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        } else {
            Picker(tweak.title, selection: Binding(get: { selected }, set: { if $0 >= 0 { model.choose($0, for: tweak) } })) {
                if selected < 0 { Text("Your own").tag(-1) }
                ForEach(Array(tweak.options.enumerated()), id: \.offset) { index, option in
                    Text(option.title).tag(index)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// The exact commands behind a switch, for anyone who wants to know or to do it by hand.
private struct TweakInfo: View {
    let model: TweaksModel
    let tweak: Tweak

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(tweak.title).font(.headline)
            Text(tweak.effect.explanation).foregroundStyle(.secondary)
            ForEach(tweak.commandSections, id: \.title) { section($0.title, $0.commands) }
            section(String(localized: "Back to the default"), tweak.keys.map { $0.command(nil) })
            if model.isChangedHere(tweak) {
                InlineNotice(text: tweak.isSwitch
                    ? String(localized: "Changed here. Turning it off brings back what was set before.")
                    : String(localized: "Changed here. Undo Changes brings back what was set before."))
            }
        }
        .padding(16)
        .frame(width: 440, alignment: .leading)
    }

    private func section(_ title: String, _ commands: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            CommandLineView(command: commands.joined(separator: "\n"))
        }
    }
}

extension Tweak {
    /// The commands behind each choice besides the default. A switch has one, turning it on.
    var commandSections: [(title: String, commands: [String])] {
        options.dropFirst().map { option in
            (isSwitch ? String(localized: "Turn on") : option.title, zip(keys, option.values).map { $0.command($1) })
        }
    }
}

private struct SudoTouchIDRow: View {
    let model: TweaksModel
    @State private var showsCommand = false

    private var command: String { SudoTouchID.terminalCommand(enable: !model.touchIDForSudo) }

    var body: some View {
        ActionRow(
            symbol: "touchid", tint: .red, title: String(localized: "Touch ID for sudo"),
            detail: String(localized: "Confirm sudo in Terminal with your finger instead of the password. You paste one command into Terminal. It changes /etc/pam.d/sudo_local, the file Apple provides for this.")
        ) {
            Toggle(String(localized: "Touch ID for sudo"), isOn: Binding(get: { model.touchIDForSudo }, set: { _ in showsCommand = true }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .popover(isPresented: $showsCommand, arrowEdge: .bottom) { instructions }
        }
        .onChange(of: model.touchIDForSudo) { showsCommand = false }
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.touchIDForSudo ? "Turn off Touch ID for sudo" : "Turn on Touch ID for sudo").font(.headline)
            Text("Paste this into Terminal, press Return and enter your password. Nothing shows while you type. If macOS asks whether Terminal may administer your computer, choose Allow.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(String(localized: "Copy and Open Terminal")) { model.copyAndOpenTerminal(command) }
                .glassProminentButton()
            CommandLineView(command: command)
        }
        .padding(16)
        .frame(width: 560, alignment: .leading)
    }
}

private struct DockGapRow: View {
    let model: TweaksModel

    var body: some View {
        ActionRow(
            symbol: "square.split.2x1", tint: .indigo, title: String(localized: "Gaps between Dock icons"),
            detail: String(localized: "Adds an empty tile after your apps. Drag it where you want it, or out of the Dock to remove it.")
        ) {
            HStack(spacing: 8) {
                if model.dockGaps > 0 {
                    Button(String(localized: "Remove \(model.dockGaps)")) { model.removeDockGaps() }
                }
                Menu(String(localized: "Add")) {
                    Button(String(localized: "Small Gap")) { model.addDockGap(small: true) }
                    Button(String(localized: "Wide Gap")) { model.addDockGap(small: false) }
                }
                .fixedSize()
            }
            .controlSize(.small)
        }
    }
}

private struct MaintenanceRow: View {
    let model: TweaksModel
    let task: MaintenanceTask
    @State private var confirming = false

    var body: some View {
        ActionRow(symbol: task.symbol, tint: .green, title: task.title, detail: task.detail) {
            HStack(spacing: 8) {
                if model.running == task {
                    ProgressView().controlSize(.small)
                } else if model.finished == task {
                    Label(String(localized: "Done"), systemImage: "checkmark").font(.caption).foregroundStyle(.green)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
                Button {
                    if task == .rebuildSpotlight { confirming = true } else { model.run(task) }
                } label: {
                    if task.needsPassword {
                        Label(String(localized: "Run"), systemImage: "lock")
                    } else {
                        Text("Run")
                    }
                }
                .controlSize(.small)
                .disabled(model.running != nil)
                .help(task.needsPassword ? String(localized: "macOS asks for your password") : task.title)
            }
            .motion(Motion.layout, value: model.running)
            .motion(Motion.layout, value: model.finished)
        }
        .confirmationDialog(String(localized: "Rebuild the Spotlight index?"), isPresented: $confirming) {
            Button(String(localized: "Rebuild")) { model.run(task) }
        } message: {
            Text("macOS deletes the search index of this disk and builds a new one. Until that is done, search finds less and the Mac works harder. Your files are not touched.")
        }
    }
}

/// Places in System Settings that make more difference than any hidden switch.
private struct SettingsLink: Hashable {
    let symbol: String
    let title: String
    let detail: String
    let address: String

    static var all: [SettingsLink] {
        [
            SettingsLink(symbol: "person.badge.key", title: String(localized: "Login Items"),
                         detail: String(localized: "Turn off apps that start with the Mac and helpers you no longer need."),
                         address: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"),
            SettingsLink(symbol: "internaldrive", title: String(localized: "Storage"),
                         detail: String(localized: "A disk that is nearly full slows everything. Keep a tenth of it free."),
                         address: "x-apple.systempreferences:com.apple.settings.Storage"),
            SettingsLink(symbol: "circle.lefthalf.filled", title: String(localized: "Reduce motion and transparency"),
                         detail: String(localized: "Under Accessibility, Display and Motion. Makes window effects lighter."),
                         address: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension")
        ]
    }
}

private struct SettingsLinkRow: View {
    let link: SettingsLink

    var body: some View {
        ActionRow(symbol: link.symbol, tint: .gray, title: link.title, detail: link.detail) {
            Button(String(localized: "Open…")) {
                if let url = URL(string: link.address) { NSWorkspace.shared.open(url) }
            }
            .controlSize(.small)
        }
    }
}

// MARK: Cards

struct KeepAwakeMenu: View {
    let keepAwake: KeepAwake
    @AppStorage("keepAwake.display") private var keepsDisplayOn = false

    var body: some View {
        Menu {
            ForEach(KeepAwake.durations, id: \.title) { duration in
                Button(duration.title) { keepAwake.start(for: duration.seconds, keepsDisplayOn: keepsDisplayOn) }
            }
            Divider()
            Toggle(String(localized: "Keep the display on too"), isOn: $keepsDisplayOn)
        } label: {
            Label(String(localized: "Keep Awake"), systemImage: "cup.and.saucer")
        }
        .fixedSize()
    }
}

private struct KeepAwakeCard: View {
    let keepAwake: KeepAwake
    let scenarios: ScenarioModel

    var body: some View {
        Card(fillsHeight: true) {
            CardHeader(symbol: "cup.and.saucer.fill", title: String(localized: "Keep Awake"), tint: .brown) {
                if keepAwake.session != nil || scenarios.awake.session != nil { StatusBadge(text: String(localized: "On"), color: .orange) }
            }
            ScenarioNote(model: scenarios, setting: .awake)
            if let error = keepAwake.error ?? scenarios.awake.error {
                InlineNotice(text: error, level: .warning)
            } else if scenarios.awake.session == nil || keepAwake.session != nil {
                Text(keepAwake.status)
            }
            if let session = keepAwake.session {
                Button(String(localized: "Let It Sleep")) { keepAwake.stop() }
                if session.keepsDisplayOn {
                    Text("The display stays on too.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                KeepAwakeMenu(keepAwake: keepAwake)
            }
            Text("For long downloads, renders and backups. Closing the lid still puts the Mac to sleep, and quitting this app ends it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .motion(Motion.layout, value: keepAwake.session != nil)
    }
}

/// A real limit on what an app can take: only the efficiency cores.
private struct EfficiencyCard: View {
    let model: EfficiencyModel

    private func description(_ placement: EfficiencyModel.Placement?) -> String {
        switch placement {
        case .confined: String(localized: "On efficiency cores")
        case .partly: String(localized: "Some processes could not be moved")
        case .refused: String(localized: "Could not be moved")
        case nil: String(localized: "Not running")
        }
    }

    var body: some View {
        Card {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "leaf.fill", color: .green, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Efficiency cores only")
                        StatusBadge(text: String(localized: "Experimental"), color: .purple)
                    }
                    Text("Keeps chosen apps off the performance cores: much cooler and quieter, and several times slower. Good for long exports in the background, bad for calls, music and games.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Menu(String(localized: "Add App")) {
                    ForEach(model.candidates) { app in
                        Button(app.name) { model.add(app) }
                    }
                }
                .fixedSize()
                .controlSize(.small)
            }
            ForEach(model.apps) { app in
                Divider()
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 24, height: 24)
                    Text(app.name)
                    Text(description(model.placements[app.path]))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        model.remove(app)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Give \(app.name) all cores again"))
                    .accessibilityLabel(String(localized: "Remove \(app.name)"))
                }
                .transition(.opacity)
            }
            if !model.apps.isEmpty {
                Text("Works while Gliese runs. Quitting it gives every app all cores again.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .motion(Motion.layout, value: model.apps.map(\.id))
    }
}

private struct EnergyCard: View {
    let model: TweaksModel
    let scenarios: ScenarioModel

    private var modes: [EnergyMode] {
        EnergyMode.allCases.filter { $0 != .highPower || model.energy.supportsHighPower }
    }

    var body: some View {
        Card(fillsHeight: true) {
            CardHeader(symbol: "bolt.fill", title: String(localized: "Energy Mode"), tint: Module.power.tint)
            ScenarioNote(model: scenarios, setting: .energy)
            ForEach([PowerSource.adapter, .battery].filter { model.energy.modes[$0] != nil }, id: \.self) { source in
                HStack {
                    Text(source == .adapter ? String(localized: "On adapter") : String(localized: "On battery"))
                    Spacer(minLength: 8)
                    Picker(String(localized: "Energy mode"), selection: Binding(
                        get: { model.energy.modes[source] ?? .automatic },
                        set: { model.setEnergy($0, for: source) }
                    )) {
                        ForEach(modes, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            .disabled(!model.canSetEnergy)
            if let error = model.energyError { InlineNotice(text: error, level: .warning) }
            Text(model.canSetEnergy
                 ? String(localized: "Low caps the speed of the processor and graphics: cooler, quieter and slower. The same setting as under Battery in System Settings.")
                 : String(localized: "Changing it here needs the helper. It is also under Battery in System Settings."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension EnergyMode {
    var title: String {
        switch self {
        case .automatic: String(localized: "Auto")
        case .lowPower: String(localized: "Low")
        case .highPower: String(localized: "High")
        }
    }
}
