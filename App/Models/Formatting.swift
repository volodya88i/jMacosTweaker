import Core
import Foundation

enum Format {
    /// Decimals the way the user's region writes them, like every other number in macOS.
    static func decimal(_ format: String, _ value: Double) -> String {
        String(format: format, locale: .current, value)
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    static func temperature(_ celsius: Double?, unit: TemperatureUnit, withUnit: Bool = false) -> String {
        guard let celsius else { return String(localized: "N/A") }
        let value = unit == .celsius ? celsius : celsius * 9 / 5 + 32
        return "\(Int(value.rounded()))°" + (withUnit && unit == .fahrenheit ? "F" : "")
    }

    /// A step between two temperatures, such as 8 °C or 14 °F.
    static func temperatureDifference(_ celsius: Double, unit: TemperatureUnit) -> String {
        unit == .celsius ? "\(Int(celsius.rounded()))°" : "\(Int((celsius * 9 / 5).rounded()))°F"
    }

    /// No thousands separator: in regions that write it as a dot, "2.317 rpm" and "2.040 MHz" read as decimals.
    static func rpm(_ value: Double) -> String {
        "\(Int(value.rounded()))"
    }

    /// A stopped fan is not a broken reading.
    static func fanSpeed(_ value: Double) -> String {
        value == 0 ? String(localized: "Stopped") : "\(rpm(value)) rpm"
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        switch bytesPerSecond {
        case ..<1000: Format.decimal("%.0f B/s", bytesPerSecond)
        case ..<1_000_000: Format.decimal("%.0f KB/s", bytesPerSecond / 1000)
        case ..<1_000_000_000: Format.decimal("%.1f MB/s", bytesPerSecond / 1_000_000)
        default: Format.decimal("%.2f GB/s", bytesPerSecond / 1_000_000_000)
        }
    }

    /// Short enough for the menu bar.
    static func compactRate(_ bytesPerSecond: Double) -> String {
        switch bytesPerSecond {
        case ..<1000: Format.decimal("%.0fB", bytesPerSecond)
        case ..<1_000_000: Format.decimal("%.0fK", bytesPerSecond / 1000)
        case ..<1_000_000_000: Format.decimal("%.1fM", bytesPerSecond / 1_000_000)
        default: Format.decimal("%.1fG", bytesPerSecond / 1_000_000_000)
        }
    }

    static func display(celsius: Double, unit: TemperatureUnit) -> Double {
        unit == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    static func celsius(display: Double, unit: TemperatureUnit) -> Double {
        unit == .celsius ? display : (display - 32) * 5 / 9
    }

    static func watts(_ value: Double?) -> String {
        guard let value else { return String(localized: "N/A") }
        return Format.decimal("%.1f W", value)
    }

    static func gigabytes(_ bytes: UInt64) -> String {
        Format.decimal("%.1f", Double(bytes) / 1_073_741_824)
    }

    static func memory(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        return megabytes < 1000 ? "\(Int(megabytes.rounded())) MB" : "\(gigabytes(bytes)) GB"
    }

    /// Disk sizes in powers of ten, like the Finder.
    static func storage(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1e9
        if gigabytes >= 1000 { return Format.decimal("%.1f TB", gigabytes / 1000) }
        return Format.decimal(gigabytes < 10 ? "%.1f GB" : "%.0f GB", gigabytes)
    }

    static func megahertz(_ value: Double?) -> String {
        guard let value else { return String(localized: "N/A") }
        return "\(Int(value.rounded())) MHz"
    }

    static func longDuration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 1440 ? "\(minutes / 1440) d \(minutes % 1440 / 60) h" : duration(minutes: minutes)
    }

    static func duration(minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    static func sensorValue(_ value: Double, kind: SensorKind, unit: TemperatureUnit) -> String {
        switch kind {
        case .temperature: temperature(value, unit: unit)
        case .voltage: Format.decimal("%.3f V", value)
        case .current: Format.decimal("%.3f A", value)
        case .power: Format.decimal("%.1f W", value)
        }
    }
}

extension ProcessInfo.ThermalState {
    var title: String {
        switch self {
        case .nominal: String(localized: "Normal")
        case .fair: String(localized: "Warm")
        case .serious: String(localized: "Hot, slowed down")
        case .critical: String(localized: "Critical, slowed down")
        @unknown default: String(localized: "N/A")
        }
    }
}

extension BatteryState {
    var title: String {
        switch self {
        case .charging: String(localized: "Charging")
        case .discharging: String(localized: "On battery")
        case .notCharging: String(localized: "Not charging")
        }
    }
}

extension MemoryPressure {
    var title: String {
        switch self {
        case .normal: String(localized: "Normal")
        case .warning: String(localized: "Warning")
        case .critical: String(localized: "Critical")
        case .unknown: String(localized: "N/A")
        }
    }
}

extension CPUCoreKind {
    /// Nil where macOS does not tell the cores apart.
    var title: String? {
        switch self {
        case .superCore: String(localized: "Super cores")
        case .performance: String(localized: "Performance cores")
        case .efficiency: String(localized: "Efficiency cores")
        case .unknown: nil
        }
    }
}

extension SensorGroup {
    var title: String {
        switch self {
        case .cpu: String(localized: "CPU")
        case .cpuSuper: String(localized: "S-cores (super)")
        case .cpuPerformance: String(localized: "P-cores (performance)")
        case .cpuEfficiency: String(localized: "E-cores (efficiency)")
        case .gpu: String(localized: "GPU")
        case .soc: String(localized: "SoC")
        case .ssd: String(localized: "SSD")
        case .battery: String(localized: "Battery")
        case .enclosure: String(localized: "Enclosure")
        case .electrical: String(localized: "Voltage, current and power")
        case .other: String(localized: "Other")
        }
    }
}
