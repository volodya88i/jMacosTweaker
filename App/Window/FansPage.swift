import AppKit
import Core
import Shared
import SwiftUI
import UniformTypeIdentifiers

struct FansPage: View {
    let context: AppContext

    private var control: ControlModel { context.control }
    private var fanSettings: FanSettings { context.settings.stored.fan }
    private var store: MonitorStore { context.store }
    private var blockReason: String? { control.fanBlockReason }

    private var headerDetail: String {
        if let reason = control.helper.status?.supervisorReason {
            return String(localized: "Thermal protection active: \(reason)")
        }
        if control.isStartingFans { return String(localized: "Starting manual control…") }
        if let limit = control.fansAutoUntil {
            return String(localized: "macOS control up to \(Format.temperature(limit, unit: context.unit)), then your curve")
        }
        return control.helper.status?.fansUnderControl.isEmpty == false
            ? String(localized: "Controlled by Gliese")
            : String(localized: "Controlled by macOS")
    }

    /// The curve on show. Built-in curves are read-only, and editing one starts a Custom curve from it.
    private var shownCurve: FanCurve? {
        control.uses(.custom) ? fanSettings.customCurve : nil
    }

    /// Which cards are on the page. They make room for each other when this changes.
    private var shape: [Bool] {
        [shownCurve != nil, control.uses(.constant), fanSettings.linked, fanSettings.switchByPowerSource, fanSettings.protection.enabled, blockReason != nil]
    }

    var body: some View {
        PageScroll {
            if let reason = blockReason {
                NoticeCard(symbol: "lock.fill", title: String(localized: "Fan control is read-only"), text: reason) {
                    if needsInstall {
                        HelperInstallPanel(control: control, allowUnverified: control.isUnverifiedOnly)
                    }
                }
            }
            if let error = control.helper.lastError {
                Card { InlineNotice(text: error, level: .warning) }
            }
            Card {
                CardHeader(symbol: "fan.fill", title: String(localized: "Speed"), tint: Module.fans.tint) { Text(headerDetail) }
                FansGrid(context: context)
                if store.fans.current.contains(where: { $0.actualRPM == 0 }), control.helper.status?.fansUnderControl.isEmpty != false {
                    Text("Stopped fans are normal: macOS turns them off at low load.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if blockReason == nil { ForEach(control.notices(for: .fans), id: \.self) { InlineNotice(text: $0) } }
            }
            SectionTitle(String(localized: "Mode"))
            if context.scenarios.name(for: .fans) != nil { Card { ScenarioNote(model: context.scenarios, setting: .fans) } }
            Group {
                if fanSettings.linked {
                    PresetGrid(context: context)
                } else {
                    Card {
                        ForEach(0..<store.availability.fanCount, id: \.self) { fan in
                            if fan > 0 { Divider() }
                            LabeledContent(String(localized: "Fan \(fan + 1)")) {
                                FanPresetPicker(control: control, fan: fan).frame(maxWidth: 520)
                            }
                        }
                    }
                }
                options
                if let curve = shownCurve {
                    CurveCard(context: context, curve: curve)
                }
                ProtectionCard(control: control, protection: fanSettings.protection, unit: context.unit)
            }
            .disabled(blockReason != nil)
        }
        .motion(Motion.layout, value: shape)
        .sampling([.fans, .temperatureSummary], every: 2, engine: store.engine)
        .task { await control.refresh() }
    }

    /// The helper is missing or refuses this build, or it runs but this Mac is not verified, which a test install allows.
    private var needsInstall: Bool {
        control.needsHelperInstall || control.isUnverifiedOnly
    }

    @ViewBuilder private var options: some View {
        // Settings from a Mac with two fans can say "separately" on a Mac with one, and need a way back.
        let showsLink = store.availability.fanCount > 1 || !fanSettings.linked
        let showsConstant = control.uses(.constant)
        if showsLink || showsConstant || store.availability.hasBattery {
            Card {
                if showsConstant {
                    LabeledContent(String(localized: "Fixed speed")) {
                        HStack(spacing: 10) {
                            Slider(
                                value: Binding(get: { fanSettings.constantPercent }, set: { control.setConstant(percent: $0) }),
                                in: 0...100,
                                step: 5
                            )
                            .accessibilityLabel(String(localized: "Fixed fan speed"))
                            Text(constantLabel).monospacedDigit().foregroundStyle(.secondary).frame(width: 130, alignment: .trailing)
                        }
                        .frame(maxWidth: 420)
                    }
                    Divider()
                }
                if showsLink {
                    SwitchRow(title: String(localized: "Same setting for all fans"), isOn: Binding(
                        get: { fanSettings.linked },
                        set: { control.setLinked($0) }
                    ))
                    if store.availability.hasBattery { Divider() }
                }
                if store.availability.hasBattery {
                    AutoSwitchRow(context: context)
                }
            }
        }
    }

    /// The slider runs from the fan's hardware minimum to its maximum. Only macOS can stop a fan, in Auto.
    private var constantLabel: String {
        guard let fan = store.fans.current.first(where: { fanSettings.mode(of: $0.index) == .constant }) else { return "\(Int(fanSettings.constantPercent))%" }
        let rpm = CurveMath.rpm(percent: fanSettings.constantPercent, minimum: fan.minimumRPM, maximum: fan.maximumRPM)
        let text = "\(Format.rpm(rpm)) rpm"
        return fanSettings.constantPercent == 0 ? String(localized: "\(text) (minimum)") : text
    }
}

// MARK: Presets

/// Every mode as a card with a picture of what it does. The selected one carries the accent outline.
private struct PresetGrid: View {
    let context: AppContext
    @Namespace private var outline

    var body: some View {
        let selected = context.control.mode(of: nil)
        EvenGrid(minimum: 130, spacing: 12) {
            ForEach(FanPreset.offered, id: \.self) { preset in
                PresetCard(
                    preset: preset,
                    curve: preset == .custom ? context.settings.stored.fan.customCurve : nil,
                    constant: context.settings.stored.fan.constantPercent,
                    isSelected: preset == selected,
                    outline: outline
                ) {
                    context.control.select(preset: preset)
                }
            }
        }
        // The outline slides from the old choice to the new one.
        .motion(.snappy(duration: 0.28), value: selected)
    }
}

private struct PresetCard: View {
    let preset: FanPreset
    let curve: FanCurve?
    let constant: Double
    let isSelected: Bool
    let outline: Namespace.ID
    let action: () -> Void

    @Environment(\.dataTint) private var tint
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Label(preset.title, systemImage: preset.symbol)
                    .font(.headline)
                    .foregroundStyle(isSelected ? tint : .primary)
                    .lineLimit(1)
                    // Symbols differ in height, and the pictures below should line up across the cards.
                    .frame(height: 18)
                PresetThumbnail(preset: preset, curve: curve, constant: constant, highlighted: isSelected)
                    .frame(height: 30)
                Text(preset.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .cardSurface()
            .overlay {
                let shape = RoundedRectangle(cornerRadius: Tokens.Size.cardRadius, style: .continuous)
                shape.strokeBorder(.primary.opacity(0.06))
                if isSelected { shape.strokeBorder(tint, lineWidth: 2).matchedGeometryEffect(id: "outline", in: outline) }
            }
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Size.cardRadius))
            .opacity(isEnabled ? 1 : 0.55)
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(preset.title)
        .accessibilityHint(preset.caption)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The shape of a mode over 30 to 100 °C: a curve, a flat line, or a dashed line for macOS's own control.
private struct PresetThumbnail: View {
    let preset: FanPreset
    let curve: FanCurve?
    let constant: Double
    let highlighted: Bool

    @Environment(\.dataTint) private var tint

    var body: some View {
        Canvas { context, size in
            let color = highlighted ? tint : Color.secondary
            func y(_ percent: Double) -> CGFloat { size.height - 2 - CGFloat(percent / 100) * (size.height - 4) }
            var path = Path()
            switch preset {
            case .system:
                path.move(to: CGPoint(x: 0, y: y(20)))
                path.addCurve(to: CGPoint(x: size.width, y: y(70)), control1: CGPoint(x: size.width * 0.5, y: y(15)), control2: CGPoint(x: size.width * 0.6, y: y(75)))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                return
            case .maximum:
                path.move(to: CGPoint(x: 0, y: y(100)))
                path.addLine(to: CGPoint(x: size.width, y: y(100)))
            case .constant:
                path.move(to: CGPoint(x: 0, y: y(constant)))
                path.addLine(to: CGPoint(x: size.width, y: y(constant)))
            default:
                guard let curve, let first = curve.points.first else { return }
                func x(_ temperature: Double) -> CGFloat { CGFloat((min(max(temperature, 30), 100) - 30) / 70) * size.width }
                path.move(to: CGPoint(x: 0, y: y(first.percent)))
                for point in curve.points { path.addLine(to: CGPoint(x: x(point.temperature), y: y(point.percent))) }
                path.addLine(to: CGPoint(x: size.width, y: y(curve.points.last?.percent ?? 100)))
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: Curve

private struct CurveCard: View {
    let context: AppContext
    let curve: FanCurve

    private var control: ControlModel { context.control }
    private var fanSettings: FanSettings { context.settings.stored.fan }

    private var controlTemperature: Double? { context.store.sensors.summary?.value(for: fanSettings.sensor) }

    private var sensorOptions: [(ControlSensor, String)] {
        let summary = context.store.sensors.summary
        var options: [(ControlSensor, String)] = [(.hottest, String(localized: "Hottest sensor"))]
        // Also while the cores are too cool to report a figure.
        if summary?.coversCPU == true {
            options.append((.cpuHottest, String(localized: "CPU hottest")))
            options.append((.cpuAverage, String(localized: "CPU average")))
        }
        // Listed by the sensors this Mac has, because the cores do not report while they are powered down.
        if fanSettings.sensor == .performanceAverage || context.store.sensors.descriptors.contains(where: { $0.group == .cpuPerformance }) {
            options.append((.performanceAverage, String(localized: "P-cores average")))
        }
        if summary?.gpu != nil { options.append((.gpu, String(localized: "GPU"))) }
        if summary?.ssd != nil { options.append((.ssd, String(localized: "SSD"))) }
        if summary?.battery != nil { options.append((.battery, String(localized: "Battery"))) }
        return options
    }

    var body: some View {
        Card {
            HStack {
                if let name = control.activeSavedCurve {
                    Text(String(localized: "Curve “\(name)”")).font(.headline)
                } else {
                    Text(String(localized: "Custom curve")).font(.headline)
                    Text(String(localized: "not saved")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker(String(localized: "Temperature source"), selection: Binding(get: { fanSettings.sensor }, set: { control.setSensor($0) })) {
                    ForEach(sensorOptions, id: \.0) { Text($0.1).tag($0.0) }
                }
                .fixedSize()
            }
            CurveEditor(curve: curve, isEditable: true, currentTemperature: controlTemperature, unit: context.unit) { control.setCustomCurve($0) }
            Text(String(localized: "Drag points to edit. Double-click empty space to add a point, or a point to remove it."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(String(localized: "At 0% macOS controls the fans, so they can stop. For fans that always turn, raise the first point to 1% or more."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            ResponseRow(control: control, response: fanSettings.response)
            Divider()
            SavedCurves(context: context)
        }
    }
}

/// How long a rise must last before fans follow it.
private struct ResponseRow: View {
    let control: ControlModel
    let response: FanResponse

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Response")
                Spacer()
                Picker(String(localized: "Response"), selection: Binding(get: { response }, set: { control.setResponse($0) })) {
                    ForEach(FanResponse.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            Text(response.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension FanResponse {
    var title: String {
        switch self {
        case .fast: String(localized: "Fast")
        case .normal: String(localized: "Normal")
        case .calm: String(localized: "Calm")
        }
    }

    var caption: String {
        switch self {
        case .fast: String(localized: "Fans follow a rise after 3 seconds. Short bursts of work are heard.")
        case .normal: String(localized: "Rises shorter than 10 seconds are skipped, so a brief burst of work does not spin fans up.")
        case .calm: String(localized: "Only heat that lasts 30 seconds speeds fans up, and they speed up gently.")
        }
    }
}

/// Named curves. Click to use, right-click to rename or delete. A name already in use asks before replacing.
private struct SavedCurves: View {
    let context: AppContext
    @State private var isSaving = false
    @State private var renaming: String?
    @State private var name = ""
    @State private var pending: PendingReplace?
    /// Why the last export or import did nothing.
    @State private var fileProblem: String?

    /// What waits for the owner to confirm replacing curves of the same name.
    private enum PendingReplace: Identifiable {
        case save(String)
        case rename(from: String, to: String)
        case importing([NamedPreset], clashes: [String])

        var id: String {
            switch self {
            case let .save(name): "save \(name)"
            case let .rename(from, to): "rename \(from) \(to)"
            case let .importing(_, clashes): "import \(clashes.joined(separator: ","))"
            }
        }
    }

    private var control: ControlModel { context.control }
    private var saved: [NamedPreset] { context.settings.stored.fan.saved }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row
            if let fileProblem { InlineNotice(text: fileProblem, level: .warning) }
        }
        .alert(String(localized: "Save curve"), isPresented: $isSaving) {
            TextField(String(localized: "Name"), text: $name)
            Button(String(localized: "Save")) {
                if control.hasSavedCurve(named: name) {
                    ask(.save(name.trimmingCharacters(in: .whitespacesAndNewlines)))
                } else {
                    control.saveCurve(named: name)
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .alert(String(localized: "Rename curve"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(String(localized: "Name"), text: $name)
            Button(String(localized: "Rename")) {
                guard let old = renaming else { return }
                let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if new != old, control.hasSavedCurve(named: new) {
                    ask(.rename(from: old, to: new))
                } else {
                    control.renameCurve(old, to: new)
                }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
        .alert(replaceTitle, isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button(String(localized: "Replace"), role: .destructive) { replace(item) }
            if case let .importing(presets, clashes) = item {
                Button(String(localized: "Keep Both")) { importKeepingBoth(presets, clashes: clashes) }
            }
            Button(String(localized: "Cancel"), role: .cancel) {}
        } message: { item in
            switch item {
            case .save, .rename:
                Text("The saved curve with this name will be replaced. This cannot be undone.")
            case let .importing(_, clashes):
                Text("Already saved: \(clashes.joined(separator: ", ")). Replace them, or keep both with a number added to the imported names.")
            }
        }
    }

    private var row: some View {
        let active = control.activeSavedCurve
        return HStack(spacing: 8) {
            Text("Saved").foregroundStyle(.secondary)
            if saved.isEmpty {
                Text("None yet").foregroundStyle(.tertiary)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(saved, id: \.name) { preset in
                        Group {
                            if preset.name == active {
                                Button(preset.name) { control.applySavedCurve(preset) }.buttonStyle(.borderedProminent)
                            } else {
                                Button(preset.name) { control.applySavedCurve(preset) }.buttonStyle(.bordered)
                            }
                        }
                        .buttonBorderShape(.capsule)
                        .contextMenu {
                            Button(String(localized: "Rename…")) {
                                name = preset.name
                                renaming = preset.name
                            }
                            Button(String(localized: "Delete"), role: .destructive) { control.deleteCurve(preset.name) }
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            Menu {
                Button(String(localized: "Save Current Curve…")) {
                    name = active ?? ""
                    isSaving = true
                }
                Divider()
                Button(String(localized: "Import…"), action: importPresets)
                Button(String(localized: "Export Current Curve…"), action: exportPreset)
            } label: {
                Label(String(localized: "Curves"), systemImage: "ellipsis.circle")
            }
            .fixedSize()
        }
    }

    private var replaceTitle: String {
        switch pending {
        case let .save(name), let .rename(_, name): String(localized: "Replace “\(name)”?")
        case let .importing(_, clashes): String(localized: "Replace \(clashes.count) saved curves?")
        case nil: ""
        }
    }

    /// An alert cannot be presented from inside another alert's button, so the question waits for the first to close.
    private func ask(_ item: PendingReplace) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            pending = item
        }
    }

    private func replace(_ item: PendingReplace) {
        switch item {
        case let .save(name):
            control.saveCurve(named: name)
        case let .rename(from, to):
            control.renameCurve(from, to: to)
        case let .importing(presets, _):
            let names = Set(presets.map(\.name))
            context.settings.stored.fan.saved.removeAll { names.contains($0.name) }
            context.settings.stored.fan.saved.append(contentsOf: presets)
        }
    }

    private func importKeepingBoth(_ presets: [NamedPreset], clashes: [String]) {
        context.settings.stored.fan.saved.append(contentsOf: NamedPreset.withUniqueNames(presets, besides: Set(saved.map(\.name))))
    }

    private func exportPreset() {
        let fan = context.settings.stored.fan
        let name = control.activeSavedCurve ?? FanPreset.custom.title
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let preset = NamedPreset(name: name, curve: fan.customCurve, sensor: fan.sensor)
        fileProblem = FileExport.write(try? PresetFile.encode([preset]), to: url)
    }

    private func importPresets() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        fileProblem = nil
        guard let data = FileImport.read(url) else {
            fileProblem = FileImport.unreadable
            return
        }
        switch PresetFile.decode(data) {
        case let .success(presets):
            // Curves weaker than macOS are lifted, as everywhere else.
            let lifted = presets.map { NamedPreset(name: $0.name, curve: CurveMath.liftedToFloor($0.curve), sensor: $0.sensor) }
            let existing = Set(saved.map(\.name))
            let clashes = lifted.map(\.name).filter { existing.contains($0) }
            if lifted.isEmpty {
                fileProblem = String(localized: "Nothing was imported: this file contains no curves.")
            } else if clashes.isEmpty {
                context.settings.stored.fan.saved.append(contentsOf: lifted)
            } else {
                pending = .importing(lifted, clashes: clashes)
            }
        case let .failure(error):
            fileProblem = error.text
        }
    }
}

extension PresetFile.LoadError {
    var text: String {
        switch self {
        case .malformed: String(localized: "Nothing was imported: this is not a file with fan curves.")
        case .newerSchema: String(localized: "Nothing was imported: this file is from a newer version of Gliese.")
        case let .invalidCurve(name): String(localized: "Nothing was imported: the curve “\(name)” cannot be used. Temperature and speed have to rise from point to point.")
        }
    }
}

private struct AutoSwitchRow: View {
    let context: AppContext

    private var fan: FanSettings { context.settings.stored.fan }
    private var presets: [FanPreset] { FanPreset.offered }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SwitchRow(title: String(localized: "Switch mode by power source"), isOn: Binding(
                get: { fan.switchByPowerSource },
                set: {
                    context.settings.stored.fan.switchByPowerSource = $0
                    context.control.powerChoiceChanged()
                }
            ))
            if fan.switchByPowerSource {
                HStack(spacing: 16) {
                    picker(String(localized: "On adapter"), \.presetOnAdapter, .adapter)
                    picker(String(localized: "On battery"), \.presetOnBattery, .battery)
                    Spacer()
                }
            }
        }
    }

    private func picker(_ title: String, _ path: WritableKeyPath<FanSettings, FanPreset>, _ source: PowerSource) -> some View {
        Picker(title, selection: Binding(
            get: { context.settings.stored.fan[keyPath: path] },
            set: {
                context.settings.stored.fan[keyPath: path] = $0
                context.control.powerChoiceChanged(for: source)
            }
        )) {
            ForEach(presets, id: \.self) { Text($0.title).tag($0) }
        }
        .fixedSize()
    }
}

// MARK: Overheat protection

/// The supervisor's CPU and GPU limits, and a way to turn it off. It applies to every mode but Auto, where macOS is in
/// charge anyway. Turning it off asks first.
private struct ProtectionCard: View {
    let control: ControlModel
    let protection: OverheatProtection
    let unit: TemperatureUnit
    @State private var confirmingOff = false

    var body: some View {
        Card {
            HStack(spacing: 12) {
                SettingsIcon(symbol: "flame", color: protection.enabled ? .red : .gray, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Overheat protection")
                    Text(protection.enabled
                         ? String(localized: "When the CPU or GPU stays hot, fans step up toward the top of your curve, never past it.")
                         : String(localized: "Off. Fans follow your curve or fixed speed at any temperature, never below the macOS minimum."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Toggle(String(localized: "Overheat protection"), isOn: Binding(
                    get: { protection.enabled },
                    set: { value in
                        if value {
                            var next = protection
                            next.enabled = true
                            control.setProtection(next)
                        } else {
                            confirmingOff = true
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            if protection.enabled {
                Divider()
                limitRow(
                    String(localized: "Step fans up when the 10-second average reaches"),
                    value: protection.sustainedCelsius,
                    range: OverheatProtection.sustainedRange
                ) { value in
                    var next = protection
                    next.sustainedCelsius = value
                    // The critical limit moves up with it, so the two never cross.
                    next.criticalCelsius = max(next.criticalCelsius, value + OverheatProtection.minimumGap)
                    control.setProtection(next)
                }
                Divider()
                limitRow(
                    String(localized: "Top of the curve at once at"),
                    value: protection.criticalCelsius,
                    range: max(OverheatProtection.criticalRange.lowerBound, protection.sustainedCelsius + OverheatProtection.minimumGap)...OverheatProtection.criticalRange.upperBound
                ) { value in
                    var next = protection
                    next.criticalCelsius = value
                    control.setProtection(next)
                }
                Text("Once engaged, fans gain a quarter of their range every 5 seconds, up to your curve's highest point, until the average falls \(Format.temperatureDifference(8, unit: unit)) below the first limit. A fixed speed is its own ceiling. Defaults: \(shown(OverheatProtection.standard.sustainedCelsius)) and \(shown(OverheatProtection.standard.criticalCelsius)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if protection != .standard {
                    Button(String(localized: "Restore Defaults")) { control.setProtection(.standard) }
                        .controlSize(.small)
                }
            }
            // On or off: protection never passes the owner's curve, so this is what still acts in real overheating.
            InlineNotice(
                text: String(localized: "Last resort, always on: if the CPU or GPU averages \(shown(ChipThermals.thisMac.backstop)), or the battery \(shown(55)), for 10 seconds, fans go back to macOS control."),
                level: protection.enabled ? .normal : .warning
            )
        }
        .confirmationDialog(String(localized: "Turn off overheat protection?"), isPresented: $confirmingOff) {
            Button(String(localized: "Turn Off"), role: .destructive) {
                var next = protection
                next.enabled = false
                control.setProtection(next)
            }
        } message: {
            Text("Fans will follow your curve exactly, however hot the CPU or GPU gets, without stepping up toward its top; only the macOS minimum still applies. macOS slows the chip down to protect it, so work gets slower. At \(shown(ChipThermals.thisMac.backstop)) held for 10 seconds, fans go back to macOS.")
        }
    }

    private func shown(_ celsius: Double) -> String { Format.temperature(celsius, unit: unit, withUnit: true) }

    private func limitRow(_ title: String, value: Double, range: ClosedRange<Double>, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 12)
            Stepper(value: Binding(get: { value }, set: { set(min(max($0, range.lowerBound), range.upperBound)) }), in: range, step: 1) {
                Text(Format.temperature(value, unit: unit)).monospacedDigit().frame(minWidth: 52, alignment: .trailing)
            }
            .fixedSize()
        }
    }
}
