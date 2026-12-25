import AppKit
import SwiftUI

/// How things move. Everything is a spring without a bounce, so a change of mind halfway turns around instead of jumping.
/// Nothing here holds anything up: what is on screen takes clicks from its first frame.
enum Motion {
    /// Under the pointer: a press, a hover, a choice.
    static let touch = Animation.snappy(duration: 0.2)
    /// Things that change place or size.
    static let layout = Animation.smooth(duration: 0.32)
    /// New readings, where SwiftUI moves them. Short, because it works out every frame in the app; see `LayerView`.
    static let data = Animation.smooth(duration: 0.3)
    /// Something filling up as it appears.
    static let fill = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.7)

    /// How long each part of a page waits for the one above it, and how many wait at all.
    static let step = 0.02
    static let steps = 8

    /// Steady movement starts when a page has come to rest. The display runs slower for it, which the page would show.
    static let settled = 0.75
}

/// `withAnimation` that respects Reduce Motion.
@MainActor
func withMotion(_ animation: Animation, _ body: () -> Void) {
    withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : animation, body)
}

extension View {
    /// `animation(_:value:)` that respects Reduce Motion.
    func motion(_ animation: Animation?, value: some Equatable) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
}

extension View {
    /// For the root of a window or popover. By default a text that changes during an animation melts into the new one, and
    /// is drawn again for every frame of it, on the processor. That alone took the display from 120 frames to 60.
    func stillText() -> some View { contentTransition(.identity) }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    let animation: Animation?
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View { content.animation(reduceMotion ? nil : animation, value: value) }
}

extension EnvironmentValues {
    /// Where a new page comes from: 1 from below, for one further down in the sidebar, or -1 from above.
    @Entry var travel: CGFloat = 1
}

// MARK: Coming in

/// Fades in and glides a few points to its place. The animation covers these two effects only. As a `withAnimation` it also
/// took in the layout of the page, which was then worked out again in every frame.
struct Entrance: ViewModifier {
    var index = 0
    var distance: CGFloat = 14
    /// When the page opened. What joins it later does not wait its turn.
    var opened: TimeInterval?
    @State private var isShown = false
    @State private var delay = 0.0
    @Environment(\.travel) private var travel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18).delay(delay)) { $0.opacity(isShown ? 1 : 0) }
            .animation(reduceMotion ? nil : Motion.layout.delay(delay)) { $0.offset(y: isShown ? 0 : distance * travel) }
            .onAppear {
                if let opened, CACurrentMediaTime() - opened < 0.25 { delay = Double(min(index, Motion.steps)) * Motion.step }
                isShown = true
            }
    }
}

/// The children come in one after the other. Before macOS 15 they come in together, because a view cannot count its
/// children there.
struct Cascade<Content: View>: View {
    var distance: CGFloat = 14
    @ViewBuilder let content: Content
    @State private var opened = CACurrentMediaTime()

    var body: some View {
        if #available(macOS 15, *) {
            Group(subviews: content) { parts in
                ForEach(Array(parts.enumerated()), id: \.element.id) { index, part in
                    part.modifier(Entrance(index: index, distance: distance, opened: opened))
                }
            }
        } else {
            content.modifier(Entrance(distance: distance))
        }
    }
}

// MARK: Readings

// New readings arrive every second or two for as long as a window is open. SwiftUI works out each frame of a movement in
// the app: with graphs and bars gliding like that, an open Overview took 7% of a core instead of 1%. So these are layers.
// They get a finished picture and its movement once, and the system's compositor does the rest.

/// A view made of layers.
class LayerView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not made from a nib") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Everything the layers show, for the current size, colors and display. Nothing here moves by itself.
    func redraw(scale: CGFloat) {}

    final func redraw() {
        guard let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance { redraw(scale: window.backingScaleFactor) }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        redraw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        redraw()
    }

    override func setFrameSize(_ size: NSSize) {
        let changed = size != frame.size
        super.setFrameSize(size)
        if changed { redraw() }
    }

    static var allowsMotion: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Pixels for a layer, drawn now, with the origin at the top left. An `NSImage` as contents is drawn later, with the
    /// colors of another appearance.
    static func pixels(_ size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        guard size.width >= 1, size.height >= 1, let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.translateBy(x: 0, y: CGFloat(context.height))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(context)
        return context.makeImage()
    }

    /// A symbol in one color.
    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight).applying(.init(paletteColors: [color.usingColorSpace(.sRGB) ?? color])))
    }
}

extension CABasicAnimation {
    /// Readings glide at 60 frames per second, half of what a page switch gets on a fast display.
    static func reading(_ keyPath: String, from: Any?, to: Any?, isFirst: Bool) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = isFirst ? 0.7 : 0.55
        animation.timingFunction = isFirst ? CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1) : CAMediaTimingFunction(controlPoints: 0.35, 0, 0.15, 1)
        if !isFirst { animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) }
        return animation
    }
}

/// A graph that rises from its lower edge when it appears and glides to each new sample.
struct GraphPicture: NSViewRepresentable {
    let frame: GraphShift.Frame
    /// In a space with the origin at the top left.
    let draw: (CGContext, CGSize) -> Void

    /// Samples ever taken, samples across the width, and the values at the lower and upper edge.
    init(newest: Int, across: Double, bottom: Double, top: Double, draw: @escaping (CGContext, CGSize) -> Void) {
        frame = .init(newest: Double(newest), across: across, bottom: bottom, top: top)
        self.draw = draw
    }

    func makeNSView(context: Context) -> GraphView { GraphView() }
    func updateNSView(_ view: GraphView, context: Context) { view.show(frame, draw: draw) }

    final class GraphView: LayerView {
        private let picture = CALayer()
        private var shown: GraphShift.Frame?
        private var draw: (CGContext, CGSize) -> Void = { _, _ in }
        private var risen: CFTimeInterval?

        override init(frame: NSRect) {
            super.init(frame: frame)
            picture.anchorPoint = .zero
            layer?.addSublayer(picture)
            layer?.masksToBounds = true
        }

        func show(_ next: GraphShift.Frame, draw: @escaping (CGContext, CGSize) -> Void) {
            let last = shown
            shown = next
            self.draw = draw
            redraw()
            guard let last, last != next, let risen, CACurrentMediaTime() - risen > 0.7, Self.allowsMotion else { return }
            move(from: GraphShift.transform(from: next, to: last, size: bounds.size), isFirst: false)
        }

        override func redraw(scale: CGFloat) {
            guard bounds.width >= 1, bounds.height >= 1 else { return }
            picture.frame = bounds
            picture.contentsScale = scale
            picture.contents = Self.pixels(bounds.size, scale: scale) { draw($0, bounds.size) }
            guard risen == nil else { return }
            risen = CACurrentMediaTime()
            if Self.allowsMotion { move(from: CGAffineTransform(a: 1, b: 0, c: 0, d: 0.001, tx: 0, ty: bounds.height), isFirst: true) }
        }

        private func move(from start: CGAffineTransform, isFirst: Bool) {
            picture.add(CABasicAnimation.reading("transform", from: CATransform3DMakeAffineTransform(start), to: CATransform3DIdentity, isFirst: isFirst), forKey: "move")
        }
    }
}

/// Where the same samples lie in a graph drawn for other samples or another scale.
enum GraphShift {
    struct Frame: Equatable {
        var newest: Double
        var across: Double
        var bottom: Double
        var top: Double
    }

    static func transform(from drawn: Frame, to shown: Frame, size: CGSize) -> CGAffineTransform {
        let across = max(shown.across, 1), height = max(shown.top - shown.bottom, .leastNonzeroMagnitude)
        // After a pause there can be many new samples. The graph then moves by two of them, not across its whole width.
        let late = min(max(drawn.newest - shown.newest, 0), 2)
        let wide = drawn.across / across, tall = (drawn.top - drawn.bottom) / height
        return CGAffineTransform(
            a: wide, b: 0, c: 0, d: tall,
            tx: size.width * (1 - wide) + late * size.width / across,
            ty: size.height * (1 - tall) - (drawn.bottom - shown.bottom) / height * size.height
        )
    }
}

/// The filled part of a bar. It fills up when it appears and glides to each new value.
struct BarFill: NSViewRepresentable {
    let fraction: Double
    let color: Color
    /// From the lower edge up, instead of from left to right.
    var isUpright = false
    var radius: CGFloat?

    func makeNSView(context: Context) -> BarView { BarView(isUpright: isUpright, radius: radius) }
    func updateNSView(_ view: BarView, context: Context) { view.show(fraction, color: NSColor(color)) }

    final class BarView: LayerView {
        private let bar = CALayer()
        private let isUpright: Bool
        private let radius: CGFloat?
        private var fraction = 0.0
        private var color = NSColor.clear
        private var hasFilled = false

        init(isUpright: Bool, radius: CGFloat?) {
            self.isUpright = isUpright
            self.radius = radius
            super.init(frame: .zero)
            layer?.addSublayer(bar)
        }

        func show(_ fraction: Double, color: NSColor) {
            guard fraction != self.fraction || color != self.color else { return }
            self.fraction = fraction
            self.color = color
            redraw()
        }

        override func redraw(scale: CGFloat) {
            let size = bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let thickness = isUpright ? size.width : size.height
            let radius = radius ?? thickness / 2
            // A capsule above zero is never shorter than its round ends.
            let length = fraction > 0 ? max((isUpright ? size.height : size.width) * min(fraction, 1), isUpright ? 1.5 : radius * 2) : 0
            let key = isUpright ? "bounds.size.height" : "bounds.size.width"
            let before = hasFilled ? (bar.presentation() ?? bar).value(forKeyPath: key) : 0
            bar.anchorPoint = isUpright ? CGPoint(x: 0, y: 1) : .zero
            bar.position = CGPoint(x: 0, y: isUpright ? size.height : 0)
            bar.bounds = CGRect(x: 0, y: 0, width: isUpright ? thickness : length, height: isUpright ? length : thickness)
            // Round corners on an empty bar would leave a speck.
            bar.cornerRadius = length > 0 ? min(radius, max(length / 2, 0.75)) : 0
            bar.backgroundColor = color.cgColor
            if Self.allowsMotion, let before = before as? Double, abs(before - length) > 0.5 {
                bar.add(CABasicAnimation.reading(key, from: before, to: length, isFirst: !hasFilled), forKey: "length")
            }
            hasFilled = true
        }
    }
}

/// A number whose digits roll like those of a counter when they change. The system's `numericText` blurs them, on the
/// processor and in every frame.
struct RollingDigits: NSViewRepresentable {
    let text: String
    let size: CGFloat
    let color: Color

    func makeNSView(context: Context) -> DigitsView { DigitsView() }
    func updateNSView(_ view: DigitsView, context: Context) { view.show(text, size: size, color: NSColor(color)) }

    final class DigitsView: LayerView {
        private struct Digit {
            let character: Character
            let layer: CALayer
        }

        /// By their place from the right, so 9 becoming 10 keeps its ones in place.
        private var digits: [Int: Digit] = [:]
        private var text = ""
        private var size: CGFloat = 0
        private var color = NSColor.clear
        private var opened = CACurrentMediaTime()

        func show(_ text: String, size: CGFloat, color: NSColor) {
            guard text != self.text || size != self.size || color != self.color else { return }
            self.text = text
            self.size = size
            self.color = color
            redraw()
        }

        override func redraw(scale: CGFloat) {
            // The first readings of a page that just opened are simply there. Rolling as well, on top of the page's own
            // movement, they were a blur of two numbers.
            let rolls = Self.allowsMotion && CACurrentMediaTime() - opened > Motion.settled
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
            let layout = CTLineCreateWithAttributedString(line)
            let height = ceil(font.ascender - font.descender)
            var left = digits
            digits = [:]
            for (offset, index) in text.indices.enumerated() {
                let range = NSRange(index...index, in: text), place = text.count - offset
                let start = CTLineGetOffsetForStringIndex(layout, range.location, nil), end = CTLineGetOffsetForStringIndex(layout, range.upperBound, nil)
                let old = left[place]
                let isSame = old?.character == text[index]
                let digit = isSame ? old! : Digit(character: text[index], layer: CALayer())
                if isSame { left[place] = nil } else { layer?.addSublayer(digit.layer) }
                let glyph = line.attributedSubstring(from: range)
                // A little wider than the figure, which may reach over its own width.
                let frame = CGRect(x: start - 1, y: (bounds.height - height) / 2, width: ceil(end - start) + 2, height: height)
                let before = digit.layer.position
                digit.layer.contentsScale = scale
                digit.layer.contents = Self.pixels(frame.size, scale: scale) { _ in glyph.draw(at: CGPoint(x: 1, y: 0)) }
                digit.layer.frame = frame
                if rolls, isSame, before != digit.layer.position {
                    digit.layer.add(Self.roll("position", from: before, to: digit.layer.position), forKey: "position")
                } else if rolls, !isSame {
                    digit.layer.add(Self.roll("transform.translation.y", from: size * 0.32, to: 0), forKey: "roll")
                    digit.layer.add(Self.roll("opacity", from: 0, to: 1), forKey: "fade")
                }
                digits[place] = digit
            }
            for digit in left.values {
                guard rolls else {
                    digit.layer.removeFromSuperlayer()
                    continue
                }
                CATransaction.begin()
                CATransaction.setCompletionBlock { [layer = digit.layer] in layer.removeFromSuperlayer() }
                digit.layer.opacity = 0
                digit.layer.add(Self.roll("transform.translation.y", from: 0, to: -size * 0.32), forKey: "roll")
                digit.layer.add(Self.roll("opacity", from: 1, to: 0), forKey: "fade")
                CATransaction.commit()
            }
        }

        private static func roll(_ keyPath: String, from: Any, to: Any) -> CABasicAnimation {
            let animation = CABasicAnimation.reading(keyPath, from: from, to: to, isFirst: false)
            animation.duration = 0.4
            return animation
        }
    }
}

// MARK: Steady movement

/// A layer that keeps moving by itself, at 24 frames per second. The compositor turns or shifts a finished picture, so the
/// app does no work for it, and nothing moves while the window is covered.
class SteadyMotionView: LayerView {
    let moving = CALayer()
    /// Holds the moving layer still in place, for a mask around it.
    let stage = CALayer()

    /// How fast, relative to the animation made by `makeMotion`. Changes keep the place it is in.
    var rate: Float = 0 {
        didSet { if rate != oldValue, isSettled { run(at: rate) } }
    }
    private var isSettled = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        moving.speed = 0
        stage.addSublayer(moving)
        layer?.addSublayer(stage)
    }

    /// The picture, in the colors of the appearance in force and at the display's scale.
    func drawPicture(scale: CGFloat) {}
    func makeMotion() -> CABasicAnimation? { nil }

    private func run(at speed: Float) {
        let now = CACurrentMediaTime()
        moving.timeOffset = moving.convertTime(now, from: nil)
        moving.beginTime = now
        moving.speed = speed
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !isSettled else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Motion.settled))
            guard let self, self.window != nil, !self.isSettled else { return }
            self.isSettled = true
            self.redraw()
            self.run(at: self.rate)
        }
    }

    override func redraw(scale: CGFloat) {
        stage.frame = bounds
        drawPicture(scale: scale)
        moving.removeAllAnimations()
        guard isSettled, let motion = makeMotion() else { return }
        motion.repeatCount = .infinity
        motion.isRemovedOnCompletion = false
        motion.preferredFrameRateRange = CAFrameRateRange(minimum: 12, maximum: 24, preferred: 24)
        moving.add(motion, forKey: "steady")
    }
}

/// Tells its content whether it can be seen or is scrolled away, where movement would only cost.
struct WhileVisible<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var isVisible = true

    var body: some View {
        if #available(macOS 15, *) {
            content(isVisible).onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
        } else {
            content(true)
        }
    }
}

/// A fan that turns as fast as the real one feels: slowly at its lowest speed, briskly at its highest, and not at all when
/// it stands still.
struct SpinningFan: NSViewRepresentable {
    /// Between the lowest and the highest speed. Nil for a stopped fan.
    let share: Double?
    var size: CGFloat = 16
    var isVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> FanView { FanView() }

    func updateNSView(_ view: FanView, context: Context) {
        view.rate = reduceMotion || !isVisible ? 0 : share.map { Float(0.4 + 1.1 * min(max($0, 0), 1)) } ?? 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FanView, context: Context) -> CGSize? { CGSize(width: size, height: size) }

    final class FanView: SteadyMotionView {
        override func drawPicture(scale: CGFloat) {
            guard let image = Self.symbol("fan", size: bounds.height * 0.86, weight: .regular, color: .secondaryLabelColor) else { return }
            moving.bounds = CGRect(origin: .zero, size: image.size)
            moving.position = CGPoint(x: bounds.midX, y: bounds.midY)
            moving.contentsScale = scale
            moving.contents = Self.pixels(image.size, scale: scale) { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        }

        override func makeMotion() -> CABasicAnimation? {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            turn.duration = 1
            return turn
        }
    }
}

/// Power on its way: small arrows that drift in its direction, faster with more watts.
struct PowerStream: NSViewRepresentable {
    /// Nil or 0 for a path nothing flows on.
    let watts: Double?
    var isReversed = false
    var color = NSColor.secondaryLabelColor
    var isVisible = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height: CGFloat = 12

    /// Points per second. The root keeps 5 W visible and 100 W calm.
    static func speed(_ watts: Double?) -> Double {
        guard let watts, watts > 0.05 else { return 0 }
        return 8 + 4.5 * min(watts, 150).squareRoot()
    }

    func makeNSView(context: Context) -> StreamView { StreamView() }

    func updateNSView(_ view: StreamView, context: Context) {
        view.show(color: color, isReversed: isReversed)
        view.rate = reduceMotion || !isVisible ? 0 : Float(Self.speed(watts) / StreamView.period)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StreamView, context: Context) -> CGSize? {
        CGSize(width: proposal.width.map { $0.isFinite ? $0 : 60 } ?? 60, height: Self.height)
    }

    final class StreamView: SteadyMotionView {
        static let period = 13.0
        private var color = NSColor.secondaryLabelColor
        private var isReversed = false
        private let fade = CAGradientLayer()

        func show(color: NSColor, isReversed: Bool) {
            guard color != self.color || isReversed != self.isReversed else { return }
            self.color = color
            self.isReversed = isReversed
            redraw()
        }

        override func drawPicture(scale: CGFloat) {
            guard bounds.width > 1, let arrow = Self.symbol(isReversed ? "chevron.left" : "chevron.right", size: 7.5, weight: .bold, color: color) else { return }
            let period = Self.period, count = Int(bounds.width / period) + 2
            let size = CGSize(width: Double(count) * period, height: bounds.height)
            moving.anchorPoint = .zero
            moving.bounds = CGRect(origin: .zero, size: size)
            moving.position = CGPoint(x: -period, y: 0)
            moving.contentsScale = scale
            moving.contents = Self.pixels(size, scale: scale) { _ in
                for index in 0..<count {
                    let x = (Double(index) + 0.5) * period - arrow.size.width / 2
                    arrow.draw(in: CGRect(x: x, y: (size.height - arrow.size.height) / 2, width: arrow.size.width, height: arrow.size.height))
                }
            }
            // Fades out at both ends, so arrows neither appear nor vanish with an edge.
            fade.frame = bounds
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
            fade.locations = [0, 0.3, 0.7, 1]
            stage.mask = fade
        }

        override func makeMotion() -> CABasicAnimation? {
            let drift = CABasicAnimation(keyPath: "position.x")
            drift.fromValue = isReversed ? 0 : -Self.period
            drift.toValue = isReversed ? -Self.period : 0
            drift.duration = 1
            return drift
        }
    }
}

// MARK: Under the pointer

/// A card that is a button. It gives way a little under the press.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .motion(Motion.touch, value: configuration.isPressed)
    }
}

/// One short hop, for an icon that was just chosen or a job that was just done.
struct Hop: ViewModifier {
    let isOn: Bool
    @State private var hops = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Hops each time this becomes true.
    init(when isOn: Bool) { self.isOn = isOn }

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.keyframeAnimator(initialValue: 1.0, trigger: hops) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                CubicKeyframe(1.18, duration: 0.11)
                SpringKeyframe(1, duration: 0.4, spring: .bouncy(duration: 0.35))
            }
            .onChange(of: isOn) { if isOn { hops += 1 } }
        }
    }
}
