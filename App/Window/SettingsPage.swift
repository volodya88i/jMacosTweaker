import AppKit
import Core
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsPage: View {
    let context: AppContext
    @State private var confirmingReset = false
    @State private var pendingImport: SettingsImport?
    /// Why the last export or import did nothing.
    @State private var fileProblem: String?

    private static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        @Bindable var settings = context.settings
        Form {
            Section(String(localized: "Appearance")) {
                Picker(String(localized: "Appearance"), selection: $settings.stored.appearance) {
                    ForEach(AppearanceChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent(String(localized: "Graph color")) { AccentPicker(settings: settings) }
                Picker(String(localized: "Temperature unit"), selection: $settings.stored.temperatureUnit) {
                    ForEach(TemperatureUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section(String(localized: "General")) {
                LaunchAtLoginToggle()
            }
            Section {
                Toggle(String(localized: "High temperature"), isOn: $settings.stored.notifyHighTemperature)
                if settings.stored.notifyHighTemperature {
                    LabeledContent(String(localized: "Alert at")) {
                        HStack(spacing: 6) {
                            TextField(String(localized: "Alert at"), value: Binding(
                                get: { Format.display(celsius: settings.stored.highTemperatureAt, unit: settings.stored.temperatureUnit) },
                                set: { value in
                                    guard value.isFinite else { return }
                                    settings.stored.highTemperatureAt = min(max(Format.celsius(display: value, unit: settings.stored.temperatureUnit), 40), 120)
                                }
                            ), format: .number.precision(.fractionLength(0)))
                            .labelsHidden()
                            .frame(width: 64)
                            Text(settings.stored.temperatureUnit.title).foregroundStyle(.secondary)
                        }
                    }
                }
                Toggle(String(localized: "Charge limit reached"), isOn: $settings.stored.notifyChargeLimit)
            } header: {
                Text("Notifications")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    NotificationPermissionNote(isOn: settings.stored.notifyHighTemperature || settings.stored.notifyChargeLimit)
                    Text("A temperature alert comes at most every 15 minutes, the charge alert once each time the limit is reached.")
                        .foregroundStyle(.secondary)
                }
            }
            HistorySettings(context: context)
            UpdatesSection(settings: settings, updates: context.updates)
            HelperSection(control: context.control)
            Section(String(localized: "Data")) {
                LabeledContent(String(localized: "Settings file")) {
                    HStack {
                        Button(String(localized: "Export…")) { exportSettings() }
                        Button(String(localized: "Import…")) { importSettings() }
                    }
                }
                if let fileProblem { InlineNotice(text: fileProblem, level: .warning) }
                if let date = settings.importedOn, settings.canUndoImport {
                    LabeledContent {
                        Button(String(localized: "Undo Import")) { undoImport() }
                    } label: {
                        Text("Imported on \(date.formatted(date: .long, time: .shortened))")
                        Text("Undoing brings back the settings from before. Changes made since then are lost.")
                    }
                }
                LabeledContent(String(localized: "Reset all settings")) {
                    Button(String(localized: "Reset…"), role: .destructive) { confirmingReset = true }
                }
            }
            Section(String(localized: "About")) {
                LabeledContent(String(localized: "Version"), value: Self.version)
                LabeledContent(String(localized: "Source")) {
                    Link("github.com/volodya88i/jMacosTweaker", destination: ProjectLinks.source)
                }
                LabeledContent(String(localized: "Quit")) {
                    Button(String(localized: "Quit Gliese")) { NSApp.terminate(nil) }
                }
            }
            #if DEBUG
            Section(String(localized: "Debug")) {
                SelfMetricsView()
            }
            #endif
        }
        .formStyle(.grouped)
        .confirmationDialog(String(localized: "Reset all settings?"), isPresented: $confirmingReset) {
            Button(String(localized: "Reset"), role: .destructive) { context.control.resetAllSettings() }
        } message: {
            Text("Fans return to Auto and modules return to first-run choices. Your saved curves and scenarios are deleted. The macOS charge limit stays as it is.")
        }
        .confirmationDialog(
            String(localized: "Replace your settings with this file?"),
            isPresented: Binding(get: { pendingImport != nil }, set: { if !$0 { pendingImport = nil } }),
            presenting: pendingImport
        ) { file in
            Button(String(localized: "Replace"), role: .destructive) {
                context.settings.apply(file)
                context.control.powerSourceChanged()
            }
        } message: { file in
            Text(file.question)
        }
    }

    private func undoImport() {
        context.settings.undoImport()
        context.control.powerSourceChanged()
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Gliese-settings.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileProblem = FileExport.write(context.settings.exportData(), to: url)
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileProblem = nil
        guard let data = FileImport.read(url) else {
            fileProblem = FileImport.unreadable
            return
        }
        switch SettingsImport.read(data, over: context.settings.stored) {
        case let .success(file): pendingImport = file
        case let .failure(problem): fileProblem = problem.text
        }
    }
}

enum FileImport {
    static let unreadable = String(localized: "Nothing was imported: the file could not be read, or it is far too large.")

    /// Nil if it cannot be read. Settings and curves are a few kilobytes, so anything far larger is neither.
    static func read(_ url: URL) -> Data? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 1_000_000 else { return nil }
        return try? Data(contentsOf: url)
    }
}

enum FileExport {
    /// Returns what went wrong, or nil.
    static func write(_ data: Data?, to url: URL) -> String? {
        do {
            guard let data else { return String(localized: "The file could not be saved.") }
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return String(localized: "The file could not be saved: \(error.localizedDescription)")
        }
    }
}

/// How long the history is kept. It says which app ran when, so it must be easy to find, limit and delete.
private struct HistorySettings: View {
    let context: AppContext
    @State private var confirmingDelete = false

    var body: some View {
        @Bindable var settings = context.settings
        Section {
            Picker(String(localized: "Keep history for"), selection: $settings.stored.historyDays) {
                Text("Off").tag(0)
                Text("1 day").tag(1)
                Text("7 days").tag(7)
                Text("30 days").tag(30)
            }
            LabeledContent(String(localized: "Delete everything recorded so far")) {
                Button(String(localized: "Delete History…"), role: .destructive) { confirmingDelete = true }
            }
        } header: {
            Text("History")
        } footer: {
            Text("Once a minute: temperature, fan speed, power, battery level and the five apps that used the most. Only their names, never what you did in them. It stays on this Mac. Choosing a shorter time deletes what is older.")
                .foregroundStyle(.secondary)
        }
        .confirmationDialog(String(localized: "Delete the whole history?"), isPresented: $confirmingDelete) {
            Button(String(localized: "Delete"), role: .destructive) { context.insight.deleteHistory() }
        } message: {
            Text("This cannot be undone.")
        }
    }
}

/// "System" follows the user's accent color. Warning and critical colors always override it.
private struct AccentPicker: View {
    @Bindable var settings: AppSettings

    private var customColor: Binding<Color> {
        Binding(
            get: { Tokens.accent(settings.stored.accent) },
            set: { settings.stored.accent = .custom(NSColor($0).hexValue) }
        )
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AccentChoice.allCases, id: \.self) { choice in
                Button {
                    settings.stored.accent = choice
                } label: {
                    Circle()
                        .fill(choice == .none
                              ? AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center))
                              : AnyShapeStyle(Tokens.accent(choice)))
                        .frame(width: 16, height: 16)
                        .overlay {
                            if settings.stored.accent == choice {
                                Circle().fill(.white).frame(width: 6, height: 6)
                            }
                        }
                        .padding(2)
                }
                .buttonStyle(.plain)
                .help(choice.title)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(settings.stored.accent == choice ? .isSelected : [])
            }
            ColorPicker(String(localized: "Custom color"), selection: customColor, supportsOpacity: false)
                .labelsHidden()
        }
    }
}

/// The choice from the first launch. A copy on the disk image must not become the login item, so it waits until the app
/// runs from Applications.
@MainActor
enum LoginItem {
    private static let key = "login.wanted"
    static var wanted: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue ? true : nil, forKey: key) }
    }

    static func registerIfWanted() {
        guard wanted, Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        wanted = false
        // Settings shows the result, and says so if macOS wants an approval first.
        try? SMAppService.mainApp.register()
    }
}

/// What macOS says about opening the app at login.
struct LoginItemState: Equatable {
    var isOn = false
    var note: String?

    init() {}

    init(_ status: SMAppService.Status, failed: Bool = false) {
        // Registered, so the switch is on, but macOS will not open the app before the owner has allowed it there.
        isOn = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            note = String(localized: "Waiting for your approval in System Settings, under General > Login Items.")
        } else if failed {
            note = String(localized: "Could not change this. Check Login Items in System Settings.")
        }
    }
}

private struct LaunchAtLoginToggle: View {
    // Read when the row appears. As an initial value it was asked of the system on every redraw of the page, because
    // SwiftUI evaluates that expression each time the view is created.
    @State private var state = LoginItemState()

    var body: some View {
        Toggle(isOn: Binding(
            get: { state.isOn },
            set: { value in
                var failed = false
                do {
                    if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    failed = true
                }
                state = LoginItemState(SMAppService.mainApp.status, failed: failed)
            }
        )) {
            Text("Open at login")
            if let note = state.note { Text(note).foregroundStyle(.orange) }
        }
        .task { state = LoginItemState(SMAppService.mainApp.status) }
        // The approval is given in another app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state = LoginItemState(SMAppService.mainApp.status)
        }
    }
}

/// Opt-in, because until it is on the app makes no network request at all.
private struct UpdatesSection: View {
    @Bindable var settings: AppSettings
    let updates: UpdateChecker

    var body: some View {
        Section {
            Toggle(String(localized: "Check for updates once a day"), isOn: $settings.stored.checkForUpdates)
            if settings.stored.checkForUpdates {
                LabeledContent {
                    Button(String(localized: "Check Now")) { updates.checkNow() }
                        .disabled(updates.state == .checking)
                } label: {
                    status
                }
            }
        } header: {
            Text("Updates")
        } footer: {
            Text("Reads the latest version number from the project's GitHub page. Nothing about this Mac is sent, and nothing is downloaded or installed. With this off, the app makes no network requests.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch updates.state {
        case .off, .idle:
            Text("Not checked yet")
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…")
            }
        case let .upToDate(date):
            VStack(alignment: .leading, spacing: 2) {
                Text("Gliese is up to date")
                Text("Checked \(date.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
            }
        case let .available(release):
            VStack(alignment: .leading, spacing: 2) {
                Text("Version \(release.version.description) is available")
                Link(String(localized: "Open the release page"), destination: release.pageURL).font(.caption)
            }
        case .failed:
            Text("Could not reach GitHub").foregroundStyle(.secondary)
        }
    }
}
