import Foundation

/// How hot the CPU and GPU of a chip may get before the helper steps in. Chips differ: under full load macOS lets an M4 Max
/// run at temperatures that are already too hot on an M4 Pro. A chip that is not listed gets the lowest limits known.
public struct ChipThermals: Hashable, Sendable {
    /// What protection starts from until the owner changes it.
    public let standard: OverheatProtection
    public let sustainedRange: ClosedRange<Double>
    public let criticalRange: ClosedRange<Double>
    /// A 10 s average at or above this is the last resort, with protection on or off.
    public let backstop: Double

    /// Chosen on the only Mac measured so far, a Mac16,8 with an M4 Pro.
    public static let conservative = ChipThermals(
        standard: OverheatProtection(enabled: true, sustainedCelsius: 100, criticalCelsius: 108),
        sustainedRange: 85...105, criticalRange: 95...110, backstop: 110
    )

    /// By the name the chip reports. M4 Max: macOS itself holds 105 to 110 °C under full load, so protection starts where that
    /// ends. Apple's device tree names 110 °C as the target and 125 °C as the maximum. UNVERIFIED on a real M4 Max.
    private static let known: [String: ChipThermals] = [
        "Apple M4 Pro": conservative,
        "Apple M4 Max": ChipThermals(
            standard: OverheatProtection(enabled: true, sustainedCelsius: 110, criticalCelsius: 114),
            sustainedRange: 85...112, criticalRange: 95...115, backstop: 115
        )
    ]

    public static func named(_ chip: String) -> ChipThermals { known[chip] ?? conservative }

    /// The app and the helper run on the same Mac, so both get the same limits from here.
    public static let thisMac = named(chipName())

    private static func chipName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}
