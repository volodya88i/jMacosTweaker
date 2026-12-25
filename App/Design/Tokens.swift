import AppKit
import SwiftUI

/// The few values the native design needs beyond what the system provides. Everything else is a system color, material
/// or control, so the app follows the appearance, the accent color and Liquid Glass on macOS 26 and later by itself.
enum Tokens {
    /// Data tint for graphs and bars. "System" follows the user's accent color, as native apps do.
    static func accent(_ choice: AccentChoice) -> Color {
        switch choice {
        case .none: .accentColor
        case .blue: .blue
        case .violet: .purple
        case .teal: .teal
        case .green: .green
        case .pink: .pink
        case let .custom(hex): Color(nsColor: NSColor(hex: hex))
        }
    }

    /// Menu bar extras are monochrome unless the user picked a color on purpose.
    static func menuBarAccent(_ choice: AccentChoice) -> NSColor {
        choice == .none ? .labelColor : NSColor(accent(choice))
    }

    enum Size {
        static let cardRadius: CGFloat = 12
        static let cardPadding: CGFloat = 14
        static let pagePadding: CGFloat = 20
        static let panelWidth: CGFloat = 368
        /// Diameter of the round title bar buttons, the size macOS 26 gives its own.
        static let toolbarButton: CGFloat = 36
        static let sidebarMaximum: CGFloat = 240
        /// The narrowest a page may get. Every page has to fit into it.
        static let pageMinimum: CGFloat = 520
        /// The window can be as narrow as one page. The sidebar folds away before that.
        static let windowMinimum = NSSize(width: pageMinimum, height: 520)
        /// Room for the widest sidebar beside the narrowest page, so neither is ever cut off.
        static let sidebarNeeds: CGFloat = sidebarMaximum + pageMinimum + 1
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    /// The color of the appearance in force, with this share of its own opacity.
    func faded(_ share: CGFloat) -> NSColor {
        let color = usingColorSpace(.sRGB) ?? self
        return color.withAlphaComponent(color.alphaComponent * share)
    }

    /// The color as 0xRRGGBB, for storing a custom accent.
    var hexValue: UInt32 {
        let color = usingColorSpace(.sRGB) ?? self
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { UInt32(min(max($0, 0), 1) * 255 + 0.5) }
        return parts[0] << 16 | parts[1] << 8 | parts[2]
    }
}

/// Solid colors for Darker, an appearance macOS does not have. They sit on the system's dark appearance, so text, controls
/// and state colors stay the system's own. Only the fills change.
struct Surfaces: Equatable {
    let page: Color
    let card: Color
    /// A hairline around cards, because fills this dark are hard to tell apart.
    let edge: Color

    static let darker = Surfaces(page: gray(0.063), card: gray(0.098), edge: .white.opacity(0.04))

    private static func gray(_ value: Double) -> Color { Color(.sRGB, white: value) }
}

extension EnvironmentValues {
    /// Set at the root of each window or panel. Nil means system colors and materials.
    @Entry var surfaces: Surfaces?
    /// The data tint, resolved once at the root of each window or panel.
    @Entry var dataTint: Color = .accentColor
}

enum LevelColor {
    static func color(_ level: ValueLevel, fallback: Color) -> Color {
        switch level {
        case .normal: fallback
        case .warning: warning
        case .critical: critical
        }
    }

    // Used for text as well as bars. On light cards the system's orange reaches a contrast of 2.2 and its red 3.6, on
    // dark ones the red 3.4. These reach 4.5 on all of them.
    private static let warning = adaptive(light: (0.70, 0.31, 0), dark: (1, 0.62, 0.04))
    private static let critical = adaptive(light: (0.78, 0.12, 0.12), dark: (1, 0.42, 0.38))

    private static func adaptive(light: (Double, Double, Double), dark: (Double, Double, Double)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let (red, green, blue) = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
        })
    }

    /// Temperature to level, using the same limits as the status line.
    static func temperatureLevel(_ celsius: Double?) -> ValueLevel {
        guard let celsius else { return .normal }
        if celsius >= SystemStatus.hotCelsius { return .critical }
        if celsius >= SystemStatus.warmCelsius { return .warning }
        return .normal
    }
}

extension Module {
    /// One color per subject, the same in the sidebar, on cards, in popovers and on the Menu Bar page.
    var tint: Color {
        switch self {
        case .cpu: .blue
        case .memory: .mint
        case .gpu: .purple
        case .temperature: .red
        case .fans: .cyan
        case .battery: .green
        case .power: .orange
        case .network: .indigo
        case .disk: .gray
        }
    }
}
