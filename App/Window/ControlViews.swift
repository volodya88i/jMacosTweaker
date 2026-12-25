import AppKit
import Core
import Shared
import SwiftUI

/// Always reachable. Disabled only when there is no helper to restore anything.
struct RestoreButton: View {
    let control: ControlModel
    @State private var turns = 0.0

    var body: some View {
        Button {
            control.restoreDefaults()
            withMotion(.smooth(duration: 0.55)) { turns -= 1 }
        } label: {
            Label {
                Text("Restore System Defaults")
            } icon: {
                Image(systemName: "arrow.uturn.backward").rotationEffect(.degrees(turns * 360))
            }
        }
        .disabled(control.helper.state != .running)
        .help(String(localized: "Returns fans and charging to system control"))
    }
}

/// The mode of one fan, or of all of them. With fans set separately the shared one has nothing selected, and a choice
/// there is for all fans again.
struct FanPresetPicker: View {
    let control: ControlModel
    var presets: [FanPreset] = FanPreset.offered
    var fan: Int?

    var body: some View {
        Picker(String(localized: "Fan mode"), selection: Binding<FanPreset?>(
            get: { control.mode(of: fan) },
            set: { if let preset = $0 { control.select(preset: preset, fan: fan) } }
        )) {
            ForEach(presets, id: \.self) { preset in
                Text(preset.title).tag(Optional(preset))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

extension FanPreset {
    var symbol: String {
        switch self {
        case .system: "arrow.triangle.2.circlepath"
        case .silent: "speaker.slash"
        case .balanced: "circle.lefthalf.filled"
        case .performance: "gauge.with.dots.needle.67percent"
        case .maximum: "bolt.fill"
        case .constant: "dial.medium"
        case .custom: "slider.horizontal.3"
        }
    }

    var caption: String {
        switch self {
        case .system: String(localized: "macOS decides")
        case .silent: String(localized: "Full speed at 90°")
        case .balanced: String(localized: "Full speed at 88°")
        case .performance: String(localized: "Full speed at 82°")
        case .maximum: String(localized: "Always 100%")
        case .constant: String(localized: "One speed, any temperature")
        case .custom: String(localized: "Your own curve")
        }
    }
}

struct NativeChargeLimitPicker: View {
    let control: ControlModel
    /// Where the slider stands while it moves. macOS hears of it once it rests.
    @State private var draft: Int?

    /// With the limit in force, even if it is not one macOS offers. Another tool can set one below 80%.
    static func options(offered: [Int], limit: Int?) -> [Int] {
        guard let limit, !offered.contains(limit) else { return offered }
        return (offered + [limit]).sorted()
    }

    var body: some View {
        let options = Self.options(offered: control.chargeLimitOptions, limit: control.nativeChargeLimit)
        if options.count > 6 {
            slider(options)
        } else {
            Picker(String(localized: "Charge limit"), selection: Binding(
                get: { control.nativeChargeLimit ?? 100 },
                set: { control.setNativeChargeLimit($0) }
            )) {
                ForEach(options, id: \.self) { value in
                    Text("\(value)%").tag(value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    private func slider(_ options: [Int]) -> some View {
        let shown = draft ?? control.nativeChargeLimit ?? 100
        return HStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { Double(Self.nearest(shown, in: options)) },
                    set: { draft = options[min(max(Int($0.rounded()), 0), options.count - 1)] }
                ),
                in: 0...Double(options.count - 1), step: 1
            ) { isMoving in
                if !isMoving { commit() }
            }
            .labelsHidden()
            .accessibilityLabel(String(localized: "Charge limit"))
            .accessibilityValue("\(shown)%")
            Text("\(shown)%").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        // The arrow keys move a slider without saying when they are done.
        .task(id: draft) {
            guard draft != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            commit()
        }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        control.setNativeChargeLimit(draft)
    }

    static func nearest(_ value: Int, in options: [Int]) -> Int {
        options.indices.min { abs(options[$0] - value) < abs(options[$1] - value) } ?? 0
    }
}

/// Where a limit below 80% stands. Nothing for the others.
struct ChargeLimitStatus: View {
    let control: ControlModel

    var body: some View {
        standing.motion(Motion.layout, value: control.limitStanding)
    }

    @ViewBuilder private var standing: some View {
        switch control.limitStanding {
        case .regular: EmptyView()
        case .inForce: line("checkmark.circle", String(localized: "macOS holds this limit."))
        case .takingOver: line("clock", String(localized: "macOS is taking this limit over. That can take a minute."))
        case .whenPluggedIn: line("powerplug", String(localized: "Set. It takes effect once the Mac is plugged in."))
        case .unconfirmed: InlineNotice(text: String(localized: "macOS has not confirmed this limit, so the battery may charge past it. Choose it again, or pick 80% or more."), level: .warning)
        }
    }

    private func line(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
    }
}

/// The charge limit card. On macOS with a built-in limit this is the same setting as System Settings. The helper's own
/// engine is shown only where it has been verified, which is nowhere yet.
struct ChargeLimitSection: View {
    let context: AppContext
    let battery: BatterySnapshot

    private var control: ControlModel { context.control }
    private var charge: ChargeRequest { context.settings.stored.charge }

    var body: some View {
        Card {
            CardHeader(symbol: "bolt.batteryblock.fill", title: String(localized: "Charge Limit"), tint: Module.battery.tint) {
                // The slider shows its own value.
                if let limit = control.nativeChargeLimit, limit < 100, control.chargeLimitOptions.count <= 6 { Text("\(limit)%") }
            }
            if !control.nativeChargeOptions.isEmpty {
                NativeChargeLimitPicker(control: control)
                ChargeLimitStatus(control: control)
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint = control.lowLimitHint {
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let error = control.nativeChargeError {
                    InlineNotice(text: error, level: .warning)
                }
            } else if control.helper.status?.chargeCapability.isAvailable == true {
                if let reason = control.chargeBlockReason {
                    InlineNotice(text: reason)
                } else {
                    helperControls
                }
            } else if control.nativeChargeChecked {
                InlineNotice(text: String(localized: "This macOS has no built-in charge limit, and no verified way to set one on this Mac."))
            }
            if control.nativeChargeLimit == nil, battery.state == .notCharging, control.helper.status?.chargeAction != .inhibitCharging, !battery.fullyCharged {
                InlineNotice(text: String(localized: "macOS is holding charge right now. Optimized Battery Charging or a limit in System Settings works on its own and can stop charging below your limit."))
            }
            if let error = control.helper.lastError {
                InlineNotice(text: error, level: .warning)
            }
            ForEach(control.notices(for: .charging), id: \.self) { InlineNotice(text: $0) }
        }
    }

    private var explanation: String {
        guard let limit = control.nativeChargeLimit, limit < LowChargeLimit.lowestSupported else {
            return String(localized: "Charging stops at this level and the Mac runs from the adapter without using the battery. This is the same setting as in System Settings, under Battery.")
        }
        return String(localized: "macOS keeps this limit itself, also asleep and after a restart. If the battery is fuller, the Mac first runs from it down to the limit. About every three weeks macOS charges to 100% once. System Settings cannot show a limit below 80%, and choosing one there replaces this one.")
    }

    @ViewBuilder private var helperControls: some View {
        Toggle(String(localized: "Limit charging"), isOn: Binding(
            get: { charge.enabled },
            set: { value in control.updateCharge { $0.enabled = value } }
        ))
        if charge.enabled {
            LabeledContent(String(localized: "Limit")) {
                HStack {
                    Slider(value: Binding(
                        get: { Double(charge.limit) },
                        set: { value in control.updateCharge { $0.limit = Int(value); $0.topUp = false } }
                    ), in: 50...100, step: 5)
                    Text("\(charge.limit)%").monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
            Stepper(value: Binding(get: { charge.sailing }, set: { value in control.updateCharge { $0.sailing = value } }), in: 1...20) {
                LabeledContent(String(localized: "Resume below limit by"), value: "\(charge.sailing)%")
            }
            Toggle(String(localized: "Pause when the battery is hot"), isOn: Binding(
                get: { charge.heatProtection },
                set: { value in control.updateCharge { $0.heatProtection = value } }
            ))
            if charge.heatProtection {
                Stepper(value: Binding(get: { Int(charge.heatLimit) }, set: { value in control.updateCharge { $0.heatLimit = Double(value) } }), in: 30...50) {
                    LabeledContent(String(localized: "Hot above"), value: Format.temperature(charge.heatLimit, unit: context.unit, withUnit: true))
                }
            }
            Button(charge.topUp ? String(localized: "Cancel Top Up") : String(localized: "Top Up to 100%")) {
                control.updateCharge { $0.topUp.toggle() }
            }
        }
    }
}

/// Helper state, the exact command to run, and how to undo it. The app never asks for a password.
struct HelperSection: View {
    let control: ControlModel
    @State private var confirmingRemove = false

    private var state: (text: String, color: Color) {
        switch control.helper.state {
        case .checking: (String(localized: "Checking"), .secondary)
        case .notInstalled: (String(localized: "Not installed"), .secondary)
        case .needsRepin: (String(localized: "Needs re-pin"), .orange)
        case .notInstalledCopy: (String(localized: "Open the installed copy"), .orange)
        case .outdated: (String(localized: "Outdated"), .orange)
        case .notResponding where control.isWaitingForHelper: (String(localized: "Starting"), .secondary)
        case .notResponding: (String(localized: "Not responding"), .red)
        case .running: (String(localized: "Running"), .green)
        }
    }

    var body: some View {
        Section {
            LabeledContent(String(localized: "Status")) {
                StatusBadge(text: state.text, color: state.color)
            }
            if let status = control.helper.status {
                LabeledContent(String(localized: "Protocol"), value: "\(status.protocolVersion)")
            }
            if control.needsHelperInstall {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Fan control and Pause Charging need a small helper that runs as root. Installing copies the app to Applications, installs the helper and pins this build. Do it again after every update.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HelperInstallPanel(control: control)
                }
            }
            if !control.idleConflictNames.isEmpty {
                InlineNotice(text: String(localized: "Also installed: \(control.idleConflictNames.joined(separator: ", ")). Not running now, but it could conflict if started."))
            }
            if control.helper.state == .running {
                LabeledContent(String(localized: "Uninstall")) {
                    HStack(spacing: 8) {
                        if case .uninstall = control.installer.running { ProgressView().controlSize(.small) }
                        Button(String(localized: "Remove Helper…")) { confirmingRemove = true }
                            .disabled(control.installer.running != nil)
                    }
                }
                if let failure = control.installer.failure, control.installer.running == nil {
                    InlineNotice(text: failure, level: .warning)
                }
            }
            if control.installer.restoreUnconfirmed {
                VStack(alignment: .leading, spacing: 8) {
                    InlineNotice(text: String(localized: "The helper could not confirm that fans and charging are back to normal, so it was not removed. Try again, or restart the Mac first."), level: .warning)
                    Button(String(localized: "Remove Anyway…"), role: .destructive) { control.removeHelper(force: true) }
                        .disabled(control.installer.running != nil)
                }
            }
            switch control.installer.lastSuccess {
            case .uninstall(force: false):
                InlineNotice(text: String(localized: "Helper removed. Fans and charging are back under macOS control. The app stays in Applications."))
            case .uninstall(force: true):
                InlineNotice(text: String(localized: "Helper removed. If fans or charging do not return to normal, restart the Mac. Installing the helper again also puts back what it had changed."))
            default:
                EmptyView()
            }
            if control.energyStayedChanged {
                InlineNotice(
                    text: String(localized: "The energy mode set by a scenario could not be put back. Change it in System Settings, under Battery."),
                    level: .warning
                )
            }
        } header: {
            Text("Privileged Helper")
        } footer: {
            Text("Monitoring never needs the helper. Without it, fan control is read-only.")
                .foregroundStyle(.secondary)
        }
        .task { await control.refresh() }
        .confirmationDialog(String(localized: "Remove the helper?"), isPresented: $confirmingRemove) {
            Button(String(localized: "Remove Helper"), role: .destructive) { control.removeHelper() }
        } message: {
            Text("Fans and charging go back to macOS first. Monitoring keeps working; fan control and Pause Charging need the helper again. macOS asks for your password.")
        }
    }
}

/// Installs or updates the helper with one click. macOS asks for the password in its own dialog; the Terminal command
/// stays available for anyone who prefers it.
struct HelperInstallPanel: View {
    let control: ControlModel
    /// For a Mac that is not on the verified list: a test install that allows control anyway.
    var allowUnverified = false
    @State private var showsCommand = false

    private var title: String {
        if allowUnverified { return String(localized: "Install for Testing…") }
        switch control.helper.state {
        case .needsRepin, .outdated, .notInstalledCopy: return String(localized: "Update Helper…")
        default: return String(localized: "Install Helper…")
        }
    }

    var body: some View {
        let installer = control.installer
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    control.installHelper(allowUnverified: allowUnverified)
                } label: {
                    Label(title, systemImage: "lock.shield")
                }
                .glassProminentButton()
                .disabled(installer.running != nil)
                if installer.running != nil {
                    ProgressView().controlSize(.small)
                    Text("Installing…").foregroundStyle(.secondary)
                } else {
                    Text("macOS asks for your password. This app never sees it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if allowUnverified {
                Text("This Mac is not on the verified list. A test install lets the helper write fan and charge settings anyway. If anything looks wrong, Restore System Defaults or quit the app: fans return to macOS within 5 seconds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !allowUnverified, control.keepsTestInstall {
                Text("Testing mode stays on for this Mac. Removing the helper turns it off.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let failure = installer.failure, installer.running == nil {
                InlineNotice(text: failure, level: .warning)
            }
            DisclosureGroup(String(localized: "Use Terminal instead"), isExpanded: $showsCommand) {
                if let command = control.installCommand(allowUnverified: allowUnverified) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("The same command as the button. It copies the app to a private folder, checks that the copy is this build, and runs the installer in it.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        CommandLineView(command: command)
                    }
                    .padding(.top, 4)
                } else if let refusal = HelperInstaller.refusal(bundle: Bundle.main.bundleURL, hash: nil) {
                    InlineNotice(text: refusal, level: .warning)
                }
            }
            .font(.caption)
        }
    }
}

/// Pause Charging: sets the adapter aside so the Mac runs from its battery, until a time or a level. A backup for when
/// the macOS limit does not hold. The helper runs it, so it keeps going with the app closed.
struct ChargePauseCard: View {
    let context: AppContext
    var compact = false

    @State private var duration: TimeInterval? = 3600
    @State private var limitByLevel = true
    @State private var level = 50

    private var control: ControlModel { context.control }
    /// A pause ends at the level it was given, so one the battery is already below would end at once.
    private var levels: ClosedRange<Int>? { ChargeStateMachine.pauseLevels(below: context.store.battery.current?.percent ?? 100) }

    private static let tooLow = String(localized: "Only above 20% charge")

    static let durations: [(TimeInterval?, String)] = [
        (1800, String(localized: "30 min")), (3600, String(localized: "1 hour")), (7200, String(localized: "2 hours")),
        (14400, String(localized: "4 hours")), (nil, String(localized: "No time limit"))
    ]

    var body: some View {
        Group {
            if compact { compactRow } else { fullCard }
        }
        .motion(Motion.layout, value: control.chargePause)
        // While a pause runs, its end is checked now and then, so the card notices when the helper ends it.
        .task(id: control.chargePause) {
            while control.chargePause != nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                await control.helper.refresh()
            }
        }
    }

    private var fullCard: some View {
        Card {
            CardHeader(symbol: "pause.fill", title: String(localized: "Pause Charging"), tint: .orange) {
                if control.chargePause != nil { StatusBadge(text: String(localized: "Paused"), color: .orange) }
            }
            if let pause = control.chargePause {
                active(pause)
            } else if let reason = control.chargeBlockReason {
                InlineNotice(text: reason)
                if control.needsHelperInstall {
                    HelperInstallPanel(control: control)
                }
            } else {
                setup
            }
        }
    }

    /// One row for the menu bar popovers: state on the left, Pause or Resume on the right.
    private var compactRow: some View {
        let pause = control.chargePause
        let blocked = control.chargeBlockReason != nil
        return Card(padding: 12) {
            HStack(spacing: 10) {
                Image(systemName: pause == nil ? "bolt.batteryblock" : "pause.circle.fill")
                    .font(.title3)
                    .foregroundStyle(pause == nil ? Color.secondary : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pause == nil ? String(localized: "Charging") : String(localized: "Charging paused"))
                        .font(.subheadline.weight(.semibold))
                    Text(pause.map { String(localized: "On battery \(ControlModel.describe($0))") }
                         ?? (blocked
                             ? (control.helper.state == .running ? String(localized: "Pausing is not available on this Mac") : String(localized: "Pausing needs the helper"))
                             : levels == nil ? Self.tooLow : String(localized: "Stop charging for a while")))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 6)
                if pause != nil {
                    Button(String(localized: "Resume")) { control.resumeCharging() }
                        .glassProminentButton()
                } else if !blocked {
                    Menu(String(localized: "Pause")) {
                        Section(String(localized: "For")) {
                            ForEach(Self.durations.filter { $0.0 != nil }, id: \.1) { value, title in
                                Button(title) { control.pauseCharging(for: value, untilPercent: nil) }
                            }
                        }
                        let offered = [80, 70, 60, 50].filter { levels?.contains($0) ?? false }
                        if !offered.isEmpty {
                            Section(String(localized: "Until the battery is at")) {
                                ForEach(offered, id: \.self) { level in
                                    Button("\(level)%") { control.pauseCharging(for: nil, untilPercent: level) }
                                }
                            }
                        }
                    }
                    .fixedSize()
                    .disabled(levels == nil)
                }
            }
            .controlSize(.small)
        }
    }

    private func active(_ pause: ChargePause) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Running from the battery \(ControlModel.describe(pause)).")
                .fixedSize(horizontal: false, vertical: true)
            Button {
                control.resumeCharging()
            } label: {
                Label(String(localized: "Resume Charging"), systemImage: "bolt.fill")
            }
            .glassProminentButton()
            .controlSize(compact ? .small : .regular)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker(String(localized: "For"), selection: $duration) {
                ForEach(Self.durations, id: \.1) { value, title in Text(title).tag(value) }
            }
            .fixedSize()
            if let levels {
                let shown = min(max(level, levels.lowerBound), levels.upperBound)
                HStack {
                    Toggle(String(localized: "Or until the battery is at"), isOn: $limitByLevel)
                    Stepper(value: Binding(get: { shown }, set: { level = $0 }), in: levels, step: 5) {
                        Text("\(shown)%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                    .disabled(!limitByLevel)
                }
                Button {
                    control.pauseCharging(for: duration, untilPercent: limitByLevel ? shown : nil)
                } label: {
                    Label(String(localized: "Pause Charging"), systemImage: "pause.fill")
                }
                .glassProminentButton()
                .disabled(duration == nil && !limitByLevel)
            } else {
                InlineNotice(text: Self.tooLow)
            }
            Text("The Mac runs from its battery even on the adapter, so the level goes down. Charging comes back at the time or level you chose, at 20% at the latest, before the Mac sleeps, after a day at most, and when you press Resume. Then the macOS limit applies again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
