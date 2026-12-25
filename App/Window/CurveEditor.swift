import Core
import Shared
import SwiftUI

/// Changes to a curve. Points stay in order because each one is held between its neighbors, and never go below the macOS
/// minimum.
enum CurveEditing {
    static let temperatures = 30.0...100.0

    static func constrained(_ point: CurvePoint, index: Int, in curve: FanCurve) -> CurvePoint {
        var result = point
        let previous = index > 0 ? curve.points[index - 1] : nil
        let next = index < curve.points.count - 1 ? curve.points[index + 1] : nil
        let lowTemperature = (previous?.temperature ?? temperatures.lowerBound - 1) + 1
        let highTemperature = (next?.temperature ?? temperatures.upperBound + 1) - 1
        result.temperature = min(max(result.temperature, lowTemperature), highTemperature)
        let lowest = max(previous?.percent ?? 0, CurveMath.floorPercent(at: result.temperature))
        result.percent = min(max(result.percent, lowest), max(next?.percent ?? 100, lowest))
        return result
    }

    static func moved(_ curve: FanCurve, index: Int, temperature: Double = 0, percent: Double = 0) -> FanCurve {
        var curve = curve
        guard curve.points.indices.contains(index) else { return curve }
        var point = curve.points[index]
        point.temperature += temperature
        point.percent += percent
        curve.points[index] = constrained(point, index: index, in: curve)
        return curve
    }

    /// The curve with one more point and its index, or nil if there is one at this temperature.
    static func adding(_ point: CurvePoint, to curve: FanCurve) -> (curve: FanCurve, index: Int)? {
        guard !curve.points.contains(where: { abs($0.temperature - point.temperature) < 1 }) else { return nil }
        var curve = curve
        let index = curve.points.firstIndex { $0.temperature > point.temperature } ?? curve.points.count
        curve.points.insert(point, at: index)
        curve.points[index] = constrained(point, index: index, in: curve)
        return (curve, index)
    }

    /// A new point halfway to the next one, on the line, so the curve itself does not change. After the last point it goes
    /// halfway to the right edge.
    static func splitting(_ curve: FanCurve, after index: Int) -> (curve: FanCurve, index: Int)? {
        guard curve.points.indices.contains(index) else { return nil }
        let start = curve.points[index].temperature
        let end = index + 1 < curve.points.count ? curve.points[index + 1].temperature : temperatures.upperBound
        guard end - start >= 2 else { return nil }
        let middle = ((start + end) / 2).rounded()
        return adding(CurvePoint(temperature: middle, percent: CurveMath.percent(at: middle, curve: curve).rounded()), to: curve)
    }

    /// Nil when only two points are left.
    static func removing(_ index: Int, from curve: FanCurve) -> FanCurve? {
        guard curve.points.count > 2, curve.points.indices.contains(index) else { return nil }
        var curve = curve
        curve.points.remove(at: index)
        return curve
    }
}

/// Drag points to edit. Double-click empty space to add a point, double-click a point to remove it.
/// With the keyboard: Left and Right choose a point, Up and Down change its speed, Option with Left and Right its
/// temperature, Return adds a point after it and Delete removes it.
struct CurveEditor: View {
    let curve: FanCurve
    let isEditable: Bool
    /// Where the control temperature sits now.
    var currentTemperature: Double?
    var unit: TemperatureUnit = .celsius
    let onCommit: (FanCurve) -> Void

    /// A drag either holds one point from start to end, or holds nothing. It never picks a point up halfway.
    private enum DragTarget: Equatable {
        case idle
        case point(Int)
        case nothing
    }

    @State private var draft: FanCurve?
    @State private var target = DragTarget.idle
    /// The curve shown before, how many there were, and that count on its way to the newest: one curve bends into the next.
    @State private var previous: FanCurve?
    @State private var changes = 0.0
    /// The point the keyboard works on.
    @State private var selection = 0
    @FocusState private var isFocused: Bool
    @Environment(\.dataTint) private var tint

    /// The trailing inset leaves room for the 100 °C label and a point sitting on it.
    private static let insets = EdgeInsets(top: 10, leading: 36, bottom: 20, trailing: 20)
    private static let height: CGFloat = 230
    private var shown: FanCurve { draft ?? curve }

    private static func plot(in size: CGSize) -> CGRect {
        CGRect(
            x: insets.leading, y: insets.top,
            width: max(size.width - insets.leading - insets.trailing, 1),
            height: max(size.height - insets.top - insets.bottom, 1)
        )
    }

    private static func x(_ temperature: Double, in plot: CGRect) -> CGFloat {
        plot.minX + CGFloat((temperature - CurveEditing.temperatures.lowerBound) / (CurveEditing.temperatures.upperBound - CurveEditing.temperatures.lowerBound)) * plot.width
    }

    private static func y(_ percent: Double, in plot: CGRect) -> CGFloat {
        plot.maxY - CGFloat(percent / 100) * plot.height
    }

    private func position(_ point: CurvePoint, in size: CGSize) -> CGPoint {
        let plot = Self.plot(in: size)
        return CGPoint(x: Self.x(point.temperature, in: plot), y: Self.y(point.percent, in: plot))
    }

    private func point(at location: CGPoint, in size: CGSize) -> CurvePoint {
        let plot = Self.plot(in: size)
        let range = CurveEditing.temperatures
        let temperature = range.lowerBound + Double((location.x - plot.minX) / plot.width) * (range.upperBound - range.lowerBound)
        let percent = Double((plot.maxY - location.y) / plot.height) * 100
        return CurvePoint(
            temperature: min(max(temperature.rounded(), range.lowerBound), range.upperBound),
            percent: min(max(percent.rounded(), 0), 100)
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Bending(progress: changes, target: changes) { context, size, share in
                draw(in: &context, size: size, share: share)
            }
            .contentShape(Rectangle())
            .gesture(isEditable ? drag(size) : nil)
            .simultaneousGesture(isEditable ? SpatialTapGesture(count: 2).onEnded { doubleTap($0.location, size: size) } : nil)
            .overlay(alignment: .topLeading) {
                ForEach(Array(shown.points.enumerated()), id: \.offset) { index, point in
                    Color.clear
                        .frame(width: 20, height: 20)
                        .accessibilityElement()
                        .accessibilityLabel(String(localized: "Curve point at \(Format.temperature(point.temperature, unit: unit))"))
                        .accessibilityValue(String(localized: "\(Int(point.percent)) percent"))
                        .accessibilityAdjustableAction { direction in
                            guard isEditable else { return }
                            commit(CurveEditing.moved(shown, index: index, percent: direction == .increment ? 5 : -5))
                        }
                        .accessibilityActions {
                            if isEditable {
                                Button(String(localized: "Move to a Higher Temperature")) { commit(CurveEditing.moved(shown, index: index, temperature: 2)) }
                                Button(String(localized: "Move to a Lower Temperature")) { commit(CurveEditing.moved(shown, index: index, temperature: -2)) }
                                Button(String(localized: "Add a Point After This")) { split(after: index) }
                                Button(String(localized: "Remove Point")) { remove(index) }
                            }
                        }
                        .position(position(point, in: size))
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(height: Self.height)
        .onChange(of: shown) { old, _ in
            // Under the hand it follows at once.
            guard target == .idle else { return }
            previous = old
            withMotion(.smooth(duration: 0.4)) { changes += 1 }
        }
        .focusable(isEditable, interactions: .activate)
        .focused($isFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard isEditable else { return .ignored }
            arrow(press.key, moves: press.modifiers.contains(.option), step: press.modifiers.contains(.shift) ? 5 : 1)
            return .handled
        }
        .onKeyPress(keys: [.return, .delete, .deleteForward], phases: .down) { press in
            guard isEditable else { return .ignored }
            if press.key == .return { split(after: selection) } else { remove(selection) }
            return .handled
        }
        .help(isEditable ? String(localized: "Drag a point to change it. Double-click to add or remove one. With the keyboard, use the arrow keys, Option for the temperature, Return and Delete.") : "")
    }

    private func arrow(_ key: KeyEquivalent, moves: Bool, step: Double) {
        let index = min(selection, shown.points.count - 1)
        switch key {
        case .leftArrow where moves: commit(CurveEditing.moved(shown, index: index, temperature: -step))
        case .rightArrow where moves: commit(CurveEditing.moved(shown, index: index, temperature: step))
        case .leftArrow: selection = max(index - 1, 0)
        case .rightArrow: selection = min(index + 1, shown.points.count - 1)
        case .upArrow: commit(CurveEditing.moved(shown, index: index, percent: step))
        default: commit(CurveEditing.moved(shown, index: index, percent: -step))
        }
    }

    private func split(after index: Int) {
        guard let result = CurveEditing.splitting(shown, after: min(index, shown.points.count - 1)) else { return NSSound.beep() }
        selection = result.index
        commit(result.curve)
    }

    private func remove(_ index: Int) {
        guard let result = CurveEditing.removing(min(index, shown.points.count - 1), from: shown) else { return NSSound.beep() }
        selection = min(index, result.points.count - 1)
        commit(result)
    }

    /// The percent on its way from the previous curve to this one.
    private func percent(at temperature: Double, share: Double) -> Double {
        let now = CurveMath.percent(at: temperature, curve: shown)
        guard share < 1, let previous else { return now }
        return CurveMath.percent(at: temperature, curve: previous) * (1 - share) + now * share
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, share: Double) {
        let plot = Self.plot(in: size)
        let grid = GraphicsContext.Shading.color(.secondary.opacity(0.2))
        for percent in stride(from: 0, through: 100, by: 25) {
            let y = Self.y(Double(percent), in: plot)
            context.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) }, with: grid, lineWidth: 0.5)
            context.draw(Text("\(percent)%").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)
        }
        for temperature in stride(from: 40, through: 100, by: 10) {
            let x = Self.x(Double(temperature), in: plot)
            context.stroke(Path { $0.move(to: CGPoint(x: x, y: plot.minY)); $0.addLine(to: CGPoint(x: x, y: plot.maxY)) }, with: grid, lineWidth: 0.5)
            context.draw(Text(Format.temperature(Double(temperature), unit: unit)).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: x, y: plot.maxY + 11), anchor: .center)
        }

        drawFloor(in: &context, plot: plot)
        drawAuto(in: &context, plot: plot)

        func place(_ temperature: Double) -> CGPoint {
            position(CurvePoint(temperature: temperature, percent: percent(at: temperature, share: share)), in: size)
        }
        let points = shown.points.map { place($0.temperature) }
        let corners = share < 1 ? (shown.points + (previous?.points ?? [])).map(\.temperature).sorted().map(place) : points
        guard let first = corners.first, let last = corners.last else { return }
        var line = Path()
        line.move(to: CGPoint(x: plot.minX, y: first.y))
        for point in corners { line.addLine(to: point) }
        line.addLine(to: CGPoint(x: plot.maxX, y: last.y))
        var area = line
        area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        area.closeSubpath()
        context.fill(area, with: .linearGradient(Gradient(colors: [tint.opacity(0.22), tint.opacity(0.02)]), startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)))
        context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

        if let currentTemperature {
            let clamped = min(max(currentTemperature, CurveEditing.temperatures.lowerBound), CurveEditing.temperatures.upperBound)
            let x = Self.x(clamped, in: plot)
            context.stroke(Path { $0.move(to: CGPoint(x: x, y: plot.minY)); $0.addLine(to: CGPoint(x: x, y: plot.maxY)) }, with: .color(.orange.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            let y = Self.y(percent(at: currentTemperature, share: share), in: plot)
            context.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(.orange))
            let label = context.resolve(Text(Format.temperature(currentTemperature, unit: unit)).font(.caption2.weight(.semibold)).foregroundStyle(.orange))
            let labelSize = label.measure(in: size)
            context.draw(label, at: CGPoint(x: min(max(x, plot.minX + labelSize.width / 2), plot.maxX - labelSize.width / 2), y: plot.minY + 1), anchor: .top)
        }

        for (index, point) in points.enumerated() {
            let isHeld = target == .point(index)
            let isChosen = isHeld || (isFocused && target == .idle && index == min(selection, points.count - 1))
            let radius: CGFloat = isChosen ? 6 : 4.5
            let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(isEditable ? tint : .secondary))
            context.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            if isChosen {
                context.stroke(Path(ellipseIn: rect.insetBy(dx: -3, dy: -3)), with: .color(tint.opacity(0.6)), lineWidth: 2)
                drawValue(of: shown.points[index], at: point, in: &context, plot: plot)
            }
        }
    }

    /// What the point under the hand stands for, above it, or below it near the top.
    private func drawValue(of value: CurvePoint, at point: CGPoint, in context: inout GraphicsContext, plot: CGRect) {
        let text = Text("\(Format.temperature(value.temperature, unit: unit)) · \(Int(value.percent))%").font(.caption.weight(.semibold)).monospacedDigit()
        let label = context.resolve(text.foregroundStyle(.primary))
        let size = label.measure(in: plot.size)
        let width = size.width + 12, height = size.height + 6
        let x = min(max(point.x, plot.minX + width / 2), plot.maxX - width / 2)
        let y = point.y - 14 - height < plot.minY ? point.y + 14 + height / 2 : point.y - 14 - height / 2
        let box = Path(roundedRect: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), cornerRadius: 6)
        context.fill(box, with: .color(Color(nsColor: .windowBackgroundColor)))
        context.stroke(box, with: .color(.secondary.opacity(0.35)), lineWidth: 0.5)
        context.draw(label, at: CGPoint(x: x, y: y), anchor: .center)
    }

    /// The weakest curve allowed. The helper applies it against the hottest CPU or GPU, so it holds whatever sensor the
    /// curve follows.
    private func drawFloor(in context: inout GraphicsContext, plot: CGRect) {
        let range = CurveEditing.temperatures
        var edge = Path()
        var temperature = range.lowerBound
        edge.move(to: CGPoint(x: Self.x(temperature, in: plot), y: Self.y(CurveMath.floorPercent(at: temperature), in: plot)))
        while temperature < range.upperBound {
            temperature = min(temperature + 1, range.upperBound)
            edge.addLine(to: CGPoint(x: Self.x(temperature, in: plot), y: Self.y(CurveMath.floorPercent(at: temperature), in: plot)))
        }
        var zone = edge
        zone.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        zone.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
        zone.closeSubpath()
        context.fill(zone, with: .color(.secondary.opacity(0.12)))
        context.stroke(edge, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        // Inside the zone, in its corner, clear of the edge and of curve points at 100 °C.
        let label = context.resolve(Text("macOS minimum").font(.caption2).foregroundStyle(.secondary))
        context.draw(label, at: CGPoint(x: plot.maxX - 14, y: plot.maxY - 3), anchor: .bottomTrailing)
    }

    /// Where the curve lies at 0%, macOS has the fans.
    private func drawAuto(in context: inout GraphicsContext, plot: CGRect) {
        guard let limit = CurveMath.autoLimit(shown) else { return }
        let end = min(max(Self.x(limit, in: plot), plot.minX), plot.maxX)
        let band = CGRect(x: plot.minX, y: plot.maxY - 18, width: end - plot.minX, height: 18)
        context.fill(Path(band), with: .color(.green.opacity(0.16)))
        let label = context.resolve(Text("Auto").font(.caption2.weight(.medium)).foregroundStyle(.green))
        guard label.measure(in: band.size).width + 12 < band.width else { return }
        context.draw(label, at: CGPoint(x: band.minX + 6, y: band.midY - 1), anchor: .leading)
    }

    private func drag(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if target == .idle {
                    target = nearest(to: value.startLocation, in: size).map(DragTarget.point) ?? .nothing
                    if case let .point(index) = target { selection = index }
                }
                guard case let .point(index) = target else { return }
                var working = shown
                working.points[index] = CurveEditing.constrained(point(at: value.location, in: size), index: index, in: working)
                draft = working
            }
            .onEnded { _ in
                target = .idle
                if let draft { commit(draft) }
            }
    }

    private func nearest(to location: CGPoint, in size: CGSize) -> Int? {
        var best: (index: Int, distance: CGFloat)?
        for (index, candidate) in shown.points.enumerated() {
            let p = position(candidate, in: size)
            let distance = hypot(p.x - location.x, p.y - location.y)
            if distance < 20, distance < (best?.distance ?? .infinity) { best = (index, distance) }
        }
        return best?.index
    }

    private func doubleTap(_ location: CGPoint, size: CGSize) {
        if let index = nearest(to: location, in: size) {
            remove(index)
        } else if let result = CurveEditing.adding(point(at: location, in: size), to: shown) {
            selection = result.index
            commit(result.curve)
        }
    }

    private func commit(_ candidate: FanCurve) {
        draft = nil
        onCommit(candidate)
    }
}

/// A canvas that is drawn again while one curve bends into another, and only then.
private struct Bending: View, Animatable {
    var progress: Double
    let target: Double
    let draw: (inout GraphicsContext, CGSize, Double) -> Void

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let share = min(max(progress - target + 1, 0), 1)
        Canvas { context, size in draw(&context, size, share) }
    }
}
