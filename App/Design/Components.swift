import Core
import SwiftUI

// MARK: Surfaces

extension View {
    /// The fill of a card. The system color, unless the appearance brings its own.
    func cardSurface(radius: CGFloat = Tokens.Size.cardRadius) -> some View {
        modifier(CardSurface(radius: radius))
    }

    /// The fill behind a whole page, popover or sheet. Does nothing in the system appearances, which keep their materials.
    func pageSurface() -> some View {
        modifier(PageSurface())
    }
}

private struct CardSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.surfaces) private var surfaces
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(surfaces.map { AnyShapeStyle($0.card) } ?? AnyShapeStyle(.background.secondary), in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.primary.opacity(0.5)).allowsHitTesting(false)
                } else if let surfaces {
                    shape.strokeBorder(surfaces.edge).allowsHitTesting(false)
                }
            }
    }
}

private struct PageSurface: ViewModifier {
    @Environment(\.surfaces) private var surfaces

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(surfaces == nil ? .automatic : .hidden)
            .background { surfaces?.page.ignoresSafeArea() }
    }
}

// MARK: Containers

/// A rounded group, the same color as a grouped `Form` section in both appearances.
struct Card<Content: View>: View {
    var padding: CGFloat = Tokens.Size.cardPadding
    /// Fills the row's height, for rows sized to their tallest card. Off by default: a flexible height on every card
    /// makes SwiftUI measure each nested card several times per layout pass.
    var fillsHeight = false
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .cardSurface()
    }
}

/// Icon and title at the top of a card, with an optional accessory on the right.
struct CardHeader<Accessory: View>: View {
    let symbol: String
    let title: String
    /// The color of what the card is about, the same in every place it appears. Without one the icon is plain.
    var tint: Color?
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 7) {
            if let tint {
                SettingsIcon(symbol: symbol, color: tint, size: 18)
            } else {
                Image(systemName: symbol)
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            accessory
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension CardHeader where Accessory == EmptyView {
    init(symbol: String, title: String, tint: Color? = nil) {
        self.init(symbol: symbol, title: title, tint: tint) { EmptyView() }
    }
}

/// A scrolling page with the standard margins.
struct PageScroll<Content: View>: View {
    /// Builds what is further down only when it scrolls into view, for long pages.
    var isLazy = false
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            Group {
                if isLazy {
                    // As one piece: its parts are made while scrolling, where a fade would only be in the way.
                    LazyVStack(alignment: .leading, spacing: 16) { content }.modifier(Entrance())
                } else {
                    VStack(alignment: .leading, spacing: 16) { Cascade { content } }
                }
            }
            .padding(Tokens.Size.pagePadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .softTitleBarEdge()
    }
}

/// A small caption above a group of cards, like a `Form` section header.
struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.headline)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: Values

/// One large number with its unit, in tabular figures so it does not jitter. Only the digits that change roll.
struct BigValue: View {
    let value: String
    var unit: String = ""
    var size: CGFloat = 30
    var color: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // The text gives the place, the baseline and what VoiceOver reads. The digits are layers on top.
            Text(value)
                .font(.system(size: size, weight: .semibold))
                .opacity(0)
                .overlay { RollingDigits(text: value, size: size, color: color) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(value)
            if !unit.isEmpty {
                Text(unit)
                    .font(.system(size: max(size * 0.42, 11), weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

/// A label and a value, as in a grouped form row.
struct InfoRow: View {
    let title: String
    let value: String
    var color: Color?

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(color ?? .secondary)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 22)
        .accessibilityElement(children: .combine)
    }
}

/// A switch at the right edge with its title on the left, as in System Settings. Outside a form, a plain toggle puts the
/// switch right after its text.
struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .frame(minHeight: 22)
    }
}

/// Rows separated by inset dividers, the way a grouped form draws them.
struct InfoRows: View {
    struct Item: Identifiable {
        let title: String
        let value: String
        var color: Color?
        var id: String { title }
    }

    let items: [Item]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // By position: titles can repeat, such as two processes with the same name.
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Divider() }
                InfoRow(title: item.title, value: item.value, color: item.color)
            }
        }
    }
}

/// A colored capsule with a dot, for states such as Running or Manual. The dot carries the color and the text stays in
/// the text color: green words on pale green had a contrast of 1.9 in light mode.
struct StatusBadge: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color == .secondary ? Color.secondary : .primary)
        .motion(Motion.layout, value: text)
    }
}

/// The colored rounded square System Settings uses for its sidebar icons.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        // Scaled to fit a fixed box, so every glyph sits optically centered whatever its shape. Sizing by font
        // instead aligns glyphs to a text baseline, which left tall or wide ones visibly off-center.
        Image(systemName: symbol)
            .resizable()
            .scaledToFit()
            .fontWeight(.semibold)
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(.white)
            .frame(width: size * 0.6, height: size * 0.6)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: Bars and graphs

/// A progress capsule. The optional marker shows a limit, such as the charge limit.
struct CapsuleBar: View {
    let fraction: Double
    var tint: Color?
    var height: CGFloat = 6
    var marker: Double?

    @Environment(\.dataTint) private var dataTint

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .overlay { BarFill(fraction: min(max(fraction, 0), 1), color: tint ?? dataTint) }
            .overlay { if let marker { Mark(fraction: marker).fill(.primary.opacity(0.7)) } }
            .motion(Motion.layout, value: marker)
            .frame(height: height)
            .accessibilityHidden(true)
    }

    private struct Mark: Shape {
        var fraction: Double
        var animatableData: Double {
            get { fraction }
            set { fraction = newValue }
        }

        func path(in rect: CGRect) -> Path {
            let x = min(max(rect.width * fraction - 1, 0), rect.width - 2)
            return Path(roundedRect: CGRect(x: rect.minX + x, y: rect.minY - 3, width: 2, height: rect.height + 6), cornerRadius: 1)
        }
    }
}

/// One bar split into colored parts, such as how memory is used.
struct StackedBar: View {
    struct Part: Identifiable {
        let title: String
        let value: Double
        let color: Color
        var id: String { title }
    }

    let parts: [Part]
    var total: Double
    var height: CGFloat = 8
    @State private var isFilled = false

    var body: some View {
        let ends = parts.reduce(into: [0.0]) { $0.append($0[$0.count - 1] + $1.value / max(total, 1)) }
        Rectangle()
            .fill(.quaternary)
            .overlay {
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                    Segment(start: isFilled ? ends[index] : 0, end: isFilled ? ends[index + 1] : 0).fill(part.color)
                }
            }
            .clipShape(Capsule())
            // Only for a change that can be seen.
            .motion(Motion.data, value: ends.map { ($0 * 60).rounded() })
            .motion(Motion.fill, value: isFilled)
            .frame(height: height)
            .onAppear { isFilled = true }
            .accessibilityHidden(true)
    }

    private struct Segment: Shape {
        var start: Double
        var end: Double
        var animatableData: AnimatablePair<Double, Double> {
            get { .init(start, end) }
            set { (start, end) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            Path(CGRect(x: rect.width * start, y: rect.minY, width: max(rect.width * (end - start) - 1.5, 0), height: rect.height))
        }
    }
}

/// Small colored dots with labels, under a stacked bar.
struct Legend: View {
    let parts: [StackedBar.Part]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(parts) { part in
                HStack(spacing: 4) {
                    Circle().fill(part.color).frame(width: 7, height: 7)
                    Text(part.title)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

/// Where samples go in a graph. The newest is at the right edge. Until there are enough, the left stays empty: three
/// samples stretched over the whole width looked like a long, quiet history.
enum GraphSpace {
    static let fewest = 40

    /// The steps between samples that fill the width.
    static func across(_ count: Int) -> Double { Double(max(count, fewest) - 1) }

    static func x(_ index: Int, of count: Int, width: CGFloat) -> CGFloat {
        let slots = max(count, fewest)
        return width * CGFloat(slots - count + index) / CGFloat(slots - 1)
    }

    /// The sample nearest to a position between 0 and 1.
    static func index(at fraction: CGFloat, of count: Int) -> Int {
        let slots = max(count, fewest)
        return max(Int((min(max(fraction, 0), 1) * CGFloat(slots - 1)).rounded()) - (slots - count), 0)
    }
}

/// History graph with a soft fill.
struct Sparkline: View {
    let history: History
    /// Fixed scale keeps percentages honest. Nil scales to the visible maximum.
    var maximum: Float? = 100
    var tint: Color?
    var height: CGFloat = 36

    @Environment(\.dataTint) private var dataTint

    var body: some View {
        let color = NSColor(tint ?? dataTint), top = top, history = history
        GraphPicture(newest: history.total, across: GraphSpace.across(history.count), bottom: 0, top: Double(top)) { context, size in
            guard history.count > 1 else { return }
            let line = CGMutablePath()
            var index = 0
            history.forEach { value in
                let point = CGPoint(x: GraphSpace.x(index, of: history.count, width: size.width), y: size.height - 1 - CGFloat(min(max(value / top, 0), 1)) * (size.height - 2))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                index += 1
            }
            let area = CGMutablePath()
            area.addPath(line)
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: GraphSpace.x(0, of: history.count, width: size.width), y: size.height))
            area.closeSubpath()
            context.saveGState()
            context.addPath(area)
            context.clip()
            if let fill = CGGradient(colorsSpace: nil, colors: [color.faded(0.28).cgColor, color.faded(0.02).cgColor] as CFArray, locations: nil) {
                context.drawLinearGradient(fill, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            context.restoreGState()
            context.addPath(line)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(1.5)
            context.setLineJoin(.round)
            context.strokePath()
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private var top: Float {
        if let maximum { return maximum }
        var top: Float = 0
        history.forEach { top = max(top, $0) }
        return max(top * 1.15, 1)
    }
}

// MARK: Notices

/// Explains why something is unavailable, and always says what to do next.
struct NoticeCard<Accessory: View>: View {
    let symbol: String
    let title: String
    let text: String
    var level = ValueLevel.normal
    @ViewBuilder var accessory: Accessory

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(LevelColor.color(level, fallback: .accentColor))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(text)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    accessory.padding(.top, 4)
                }
            }
        }
    }
}

/// An inline note in a card or form.
struct InlineNotice: View {
    let text: String
    var level = ValueLevel.normal

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: level == .normal ? "info.circle" : "exclamationmark.triangle.fill")
        }
        .font(.callout)
        .foregroundStyle(LevelColor.color(level, fallback: .secondary))
    }
}

/// A Terminal command the user can select or copy.
struct CommandLineView: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(command)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            } label: {
                Label(copied ? String(localized: "Copied") : String(localized: "Copy"), systemImage: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(.symbolEffect(.replace))
            }
            .controlSize(.small)
            .motion(Motion.touch, value: copied)
        }
        .padding(8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: Liquid Glass with fallbacks

extension View {
    /// Content fades out under the title bar instead of passing below a visible bar.
    @ViewBuilder
    func softTitleBarEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// Liquid Glass on macOS 26 and later, the classic borderless look before it.
    @ViewBuilder
    func glassButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// The prominent version, for the one main action of a view.
    @ViewBuilder
    func glassProminentButton() -> some View {
        if #available(macOS 26, *) {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.borderedProminent)
        }
    }
}

// MARK: Sampling

/// Registers sampling demand while a view is on screen. Nothing on screen means no polling.
struct SamplingModifier: ViewModifier {
    let engine: SamplingEngine
    let sources: Set<SampleSource>
    let interval: TimeInterval

    func body(content: Content) -> some View {
        content.task(id: SamplingKey(sources: sources, interval: interval)) {
            guard !sources.isEmpty else { return }
            let token = await engine.register(SampleDemand(sources: sources, interval: interval))
            await withTaskCancellationHandler {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3600))
                }
            } onCancel: {
                Task { await engine.remove(token) }
            }
        }
    }
}

private struct SamplingKey: Hashable {
    let sources: Set<SampleSource>
    let interval: TimeInterval
}

extension View {
    func sampling(_ sources: Set<SampleSource>, every interval: TimeInterval = 1, engine: SamplingEngine) -> some View {
        modifier(SamplingModifier(engine: engine, sources: sources, interval: interval))
    }
}

/// A plain button that keeps its colors while disabled or pressed.
struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// The two round buttons in the title bar. The system's glass circle is a solid gray on dark pages and drew more attention
/// than the page, so this one is only a hint of a circle until the pointer is over it.
struct TitleBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TitleBarButtonBody(configuration: configuration)
    }

    private struct TitleBarButtonBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        private var fill: Double {
            guard isEnabled else { return 0.03 }
            return configuration.isPressed ? 0.14 : isHovered ? 0.09 : 0.03
        }

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isEnabled ? .secondary : .tertiary)
                .frame(width: Tokens.Size.toolbarButton, height: Tokens.Size.toolbarButton)
                .background(.primary.opacity(fill), in: .circle)
                .contentShape(.circle)
                .onHover { isHovered = $0 }
                .scaleEffect(configuration.isPressed ? 0.93 : 1)
                .motion(Motion.touch, value: fill)
        }
    }
}
