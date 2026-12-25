import Core
import SwiftUI

/// The main window: a native sidebar and one page. On macOS 26 and later the sidebar and toolbar are Liquid Glass by
/// themselves, because both are stock components.
struct RootView: View {
    let context: AppContext

    var body: some View {
        @Bindable var context = context
        NavigationSplitView(columnVisibility: Binding(
            get: { context.sidebar.isVisible ? .all : .detailOnly },
            // Dragging the divider to the edge hides the sidebar too.
            set: { if ($0 != .detailOnly) != context.sidebar.isVisible { context.toggleSidebar() } }
        )) {
            Sidebar(context: context, selection: $context.section)
                .navigationSplitViewColumnWidth(min: 190, ideal: 212, max: Tokens.Size.sidebarMaximum)
        } detail: {
            page
                .frame(minWidth: Tokens.Size.pageMinimum, maxWidth: .infinity, maxHeight: .infinity)
                .overlay { TitleBarSurface(page: context.surfaces?.page) }
                .pageSurface()
        }
        // One toolbar for the whole window, attached outside the page switch and never changed by a page. Rebuilding it
        // on every switch was slow, and a page without it made the title bar shorter, so the window buttons jumped.
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { RestoreButton(control: context.control).buttonStyle(TitleBarButtonStyle()).padding(.trailing, 4) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) { RestoreButton(control: context.control).buttonStyle(TitleBarButtonStyle()).padding(.trailing, 4) }
            }
        }
        .environment(\.dataTint, context.dataTint)
        .environment(\.surfaces, context.surfaces)
        .stillText()
        .environment(\.travel, context.comesFromBelow ? 1 : -1)
        .sheet(isPresented: Binding(
            get: { context.settings.showsOnboarding },
            set: { if !$0 { context.settings.stored.hasCompletedOnboarding = true } }
        )) {
            OnboardingView(context: context)
                .pageSurface()
                .environment(\.surfaces, context.surfaces)
        }
    }

    @ViewBuilder private var page: some View {
        switch context.section {
        case .dashboard: DashboardPage(context: context)
        case .fans: FansPage(context: context)
        case .sensors: SensorsPage(context: context)
        case .performance: PerformancePage(context: context)
        case .battery: BatteryPage(context: context)
        case .scenarios: ScenariosPage(context: context)
        case .tweaks: TweaksPage(context: context)
        case .widgets: WidgetsPage(context: context)
        case .settings: SettingsPage(context: context).modifier(Entrance())
        }
    }
}

/// The title bar in Darker: the page's own color, with a soft lower edge that content slides under.
/// The system's is a lighter gray, and flashed up each time a page came in.
private struct TitleBarSurface: View {
    let page: Color?

    var body: some View {
        if let page {
            GeometryReader { geometry in
                let bar = geometry.safeAreaInsets.top, edge: CGFloat = 12
                LinearGradient(stops: [.init(color: page, location: 0), .init(color: page, location: bar / (bar + edge)), .init(color: page.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: bar + edge)
                    .offset(y: -bar)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct Sidebar: View {
    let context: AppContext
    @Binding var selection: WindowSection

    var body: some View {
        List(selection: Binding(get: { selection }, set: { if let value = $0 { selection = value } })) {
            Section(String(localized: "Monitoring")) { rows(WindowSection.monitoring) }
            if WindowSection.control.contains(where: context.isAvailable) {
                Section(String(localized: "Control")) { rows(WindowSection.control) }
            }
            Section(String(localized: "App")) { rows(WindowSection.app) }
        }
        .listStyle(.sidebar)
        .pageSurface()
        .safeAreaInset(edge: .bottom) {
            if let release = context.updates.noticeRelease {
                UpdateNotice(release: release, updates: context.updates)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .motion(Motion.layout, value: context.updates.noticeRelease?.version)
    }

    private func rows(_ sections: [WindowSection]) -> some View {
        ForEach(sections.filter(context.isAvailable)) { section in
            Label {
                Text(section.title)
            } icon: {
                SettingsIcon(symbol: section.symbol, color: section.tint)
                    .modifier(Hop(when: selection == section))
            }
            .tag(section)
        }
    }
}

/// A newer release, at the foot of the sidebar. Opens the release page; never downloads anything.
private struct UpdateNotice: View {
    let release: LatestRelease
    let updates: UpdateChecker

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(String(localized: "Version \(release.version.description) is available"), systemImage: "arrow.down.circle")
                .font(.callout.weight(.medium))
            HStack(spacing: 8) {
                Link(String(localized: "Release Notes"), destination: release.pageURL)
                Spacer()
                Button(String(localized: "Later")) { updates.dismiss() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(10)
        .cardSurface(radius: 10)
        .padding(10)
    }
}

/// First run: what the app does, and the two choices that decide whether it is of use tomorrow.
struct OnboardingView: View {
    let context: AppContext
    @Environment(\.dismiss) private var dismiss
    @State private var opensAtLogin = true

    var body: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("Welcome to Gliese")
                .font(.title2.weight(.semibold))
            VStack(alignment: .leading, spacing: 14) {
                Cascade {
                    feature("thermometer.variable", .orange, String(localized: "See why your Mac is warm"),
                            String(localized: "Overview names the app behind it and keeps a history. All of it stays on this Mac."))
                    if context.store.availability.hasFans || context.store.availability.hasBattery {
                        feature("fan.fill", .cyan, controlTitle,
                                String(localized: "This part needs a small helper. You add and remove it with one click, and macOS asks for your password in its own window."))
                    }
                    feature("wand.and.stars", .pink, String(localized: "Set macOS up your way"),
                            String(localized: "Useful settings in one place, many of them hidden. Each one can be undone."))
                    feature("menubar.rectangle", .indigo, String(localized: "It lives in the menu bar"),
                            String(localized: "Click an item there for details. Closing the window does not quit the app."))
                }
            }
            .frame(maxWidth: 380)
            Toggle(String(localized: "Open at login"), isOn: $opensAtLogin)
                .toggleStyle(.checkbox)
            HStack {
                if context.control.needsHelperInstall {
                    Button(context.store.availability.hasFans ? String(localized: "Set Up Fan Control…") : String(localized: "Set Up Charging…")) {
                        context.section = .settings
                        finish()
                        context.control.installHelper()
                    }
                    .glassButton()
                }
                Spacer()
                Button(String(localized: "Get Started")) { finish() }
                    .glassProminentButton()
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(28)
        .frame(width: 460)
    }

    private var controlTitle: String {
        switch (context.store.availability.hasFans, context.store.availability.hasBattery) {
        case (true, true): String(localized: "Quieter fans, longer battery life")
        case (true, false): String(localized: "Quieter or cooler, as you like")
        default: String(localized: "Longer battery life")
        }
    }

    private func finish() {
        context.settings.stored.hasCompletedOnboarding = true
        LoginItem.wanted = opensAtLogin
        LoginItem.registerIfWanted()
        dismiss()
    }

    private func feature(_ symbol: String, _ color: Color, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(color)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
