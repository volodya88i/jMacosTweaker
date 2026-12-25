import AppKit
import Core
import SwiftUI

/// Press and hold on a temperature chart to read any moment: a line, a dot on every curve, the time and the temperatures.
/// With the keyboard the arrows step through the samples, and VoiceOver reads them as a slider.
/// Drawn by a plain `NSView`, at most 30 times a second. Measured: drawing is cheap, but every change makes the whole window
/// go through an update, and a mouse reports up to 120 positions a second.
struct TemperatureRuler: NSViewRepresentable {
    let context: AppContext
    let areas: [TemperatureArea]

    func makeNSView(context: Context) -> TemperatureRulerView {
        let view = TemperatureRulerView()
        view.toolTip = String(localized: "Press and hold to read a value")
        return view
    }

    /// Runs once per sample, not per movement.
    func updateNSView(_ view: TemperatureRulerView, context: Context) {
        let sensors = self.context.store.sensors
        let count = sensors.summaryTimes.count
        view.unit = self.context.unit
        view.times = sensors.summaryTimes.elements
        view.scale = TemperatureChart.Scale(sensors, areas)
        view.series = areas.compactMap { area in
            guard let history = sensors.areaHistory[area] else { return nil }
            // An area that started reporting later has a shorter history. The newest entries line up, not the oldest.
            let values = history.elements.suffix(count)
            return .init(title: area.title, color: NSColor(TemperatureChart.color(area)), values: Array(repeating: .nan, count: count - values.count) + values)
        }
        view.needsDisplay = view.index != nil
    }
}

final class TemperatureRulerView: NSView {
    struct Series {
        let title: String
        let color: NSColor
        let values: [Float]
    }

    var unit = TemperatureUnit.celsius
    var times: [TimeInterval] = []
    var series: [Series] = []
    var scale: TemperatureChart.Scale?

    /// The sample under the pointer. Moving within one sample changes nothing, so it draws nothing.
    private(set) var index: Int? {
        didSet { if index != oldValue { needsDisplay = true } }
    }

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .medium
        return formatter
    }()
    private static let plain = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private static let strong = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

    override var isFlipped: Bool { true }
    /// The first click on a window in the background reads a value too.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { follow(event) }
    override func mouseDragged(with event: NSEvent) { follow(event) }
    // MARK: Keyboard and VoiceOver

    /// Reached with the keyboard only. A popover gives the focus to the first view that takes it, and the chart then
    /// opened with a thick ring around it.
    override var acceptsFirstResponder: Bool { NSApplication.shared.currentEvent?.type == .keyDown }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill() }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case NSEvent.SpecialKey.leftArrow: step(-1)
        case NSEvent.SpecialKey.rightArrow: step(1)
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) { index = nil }

    override func resignFirstResponder() -> Bool {
        index = nil
        return true
    }

    /// The first step shows the newest sample.
    func step(_ delta: Int) {
        guard times.count > 1 else { return }
        index = index.map { min(max($0 + delta, 0), times.count - 1) } ?? times.count - 1
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// The sample under the ruler, or else the newest one, in words.
    var spokenValue: String {
        guard let shown = index ?? times.indices.last, times.indices.contains(shown) else { return "" }
        let values = series.map { "\($0.title) \(text($0.values[shown]))" }
        return ([Self.clock.string(from: Date(timeIntervalSinceReferenceDate: times[shown]))] + values).joined(separator: ", ")
    }

    private func text(_ value: Float) -> String {
        value.isNaN ? "–" : Format.temperature(Double(value), unit: unit)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { String(localized: "Temperature history") }
    override func accessibilityHelp() -> String? { String(localized: "The left and right arrows step through the samples.") }
    override func accessibilityValue() -> Any? { spokenValue }

    override func accessibilityPerformIncrement() -> Bool {
        step(1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(-1)
        return true
    }

    // MARK: Mouse

    override func mouseUp(with event: NSEvent) {
        waiting = nil
        index = nil
    }

    private func follow(_ event: NSEvent) {
        move(to: convert(event.locationInWindow, from: nil).x / max(bounds.width, 1))
    }

    private static let interval = 1.0 / 30
    private var lastMove: TimeInterval = 0
    /// The newest position that came too soon after the last one. It is shown a moment later, so the ruler always ends up
    /// where the pointer stopped.
    private var waiting: CGFloat?

    func move(to fraction: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        let left = lastMove + Self.interval - now
        guard left > 0 else {
            lastMove = now
            waiting = nil
            show(fraction)
            return
        }
        let scheduled = waiting != nil
        waiting = fraction
        guard !scheduled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in
            guard let self, let next = self.waiting else { return }
            self.waiting = nil
            self.lastMove = ProcessInfo.processInfo.systemUptime
            self.show(next)
        }
    }

    private func show(_ fraction: CGFloat) {
        index = times.count > 1 ? GraphSpace.index(at: fraction, of: times.count) : nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        #if DEBUG
        // Debug builds take `--ruler`, to show it in snapshots, and `--ruler-sweep`, to measure a pointer crossing a
        // chart twice a second at 120 Hz.
        guard window != nil else { return }
        let arguments = CommandLine.arguments
        if arguments.contains("--ruler") || arguments.contains("--ruler-sweep") {
            Task { [weak self] in
                var step = 0
                while let self, self.window != nil {
                    self.move(to: arguments.contains("--ruler") ? 0.35 : CGFloat(abs(step % 120 - 60)) / 60)
                    step += 1
                    try? await Task.sleep(for: .milliseconds(8))
                }
            }
        }
        #endif
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let index, let scale, times.count > 1, times.indices.contains(index) else { return }
        let x = GraphSpace.x(index, of: times.count, width: bounds.width)
        NSColor.labelColor.withAlphaComponent(0.55).setFill()
        NSRect(x: x - 0.5, y: 0, width: 1, height: bounds.height).fill()
        for line in series where !line.values[index].isNaN {
            let dot = NSBezierPath(ovalIn: NSRect(x: x - 3.5, y: scale.y(line.values[index], bounds.height) - 3.5, width: 7, height: 7))
            line.color.setFill()
            dot.fill()
            NSColor.white.setStroke()
            dot.lineWidth = 1.2
            dot.stroke()
        }
        drawReadout(index, x: x)
    }

    private func drawReadout(_ index: Int, x: CGFloat) {
        let time = NSAttributedString(
            string: Self.clock.string(from: Date(timeIntervalSinceReferenceDate: times[index])),
            attributes: [.font: Self.plain, .foregroundColor: NSColor.secondaryLabelColor]
        )
        let cells = series.map { line -> NSAttributedString in
            let value = line.values[index]
            let text = NSMutableAttributedString(string: line.title + " ", attributes: [.font: Self.plain, .foregroundColor: NSColor.secondaryLabelColor])
            text.append(NSAttributedString(
                string: self.text(value),
                attributes: [.font: Self.strong, .foregroundColor: NSColor.labelColor]
            ))
            return text
        }
        let widths = cells.map { ceil($0.size().width) + 10 }
        let columns = (0..<2).map { column in widths.enumerated().filter { $0.offset % 2 == column }.map(\.element).max() ?? 0 }
        let row: CGFloat = 14, inset: CGFloat = 7
        let size = NSSize(
            width: max(columns[0] + 9 + columns[1], ceil(time.size().width)) + inset * 2,
            height: row * CGFloat(1 + (cells.count + 1) / 2) + 8
        )
        // On the side with more room, so the text covers neither the line nor the edge of the card.
        let box = NSRect(
            x: x < bounds.midX ? x + 10 : x - 10 - size.width, y: max((bounds.height - size.height) / 2, 0),
            width: size.width, height: min(size.height, bounds.height)
        )
        let shape = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()
        time.draw(at: NSPoint(x: box.minX + inset, y: box.minY + 3))
        for (position, cell) in cells.enumerated() {
            let left = box.minX + inset + (position % 2 == 0 ? 0 : columns[0] + 9)
            let top = box.minY + 3 + row * CGFloat(1 + position / 2)
            series[position].color.setFill()
            NSBezierPath(ovalIn: NSRect(x: left, y: top + 4, width: 6, height: 6)).fill()
            cell.draw(at: NSPoint(x: left + 10, y: top))
        }
    }
}
