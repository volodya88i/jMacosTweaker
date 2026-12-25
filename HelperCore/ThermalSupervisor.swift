import Core
import Foundation
import Shared

/// Overrides every preset and curve. Invariant 4.
///
/// The owner can move the CPU and GPU limits within `OverheatProtection`'s ranges, or turn it off (owner's request,
/// 2026-11-26). Its boost stops at the top of the owner's curve, so a last-resort check remains, on or off, that no
/// setting removes: CPU or GPU averaging the chip's `backstop`, or the battery 55 °C, for 10 s hands fans back to macOS,
/// which is never less safe than the default.
///
/// Judges averages over a window, not single samples: on an M4 Pro the hottest P-core passes 95 to 100 °C for a second
/// or two on any burst of work, and an instant trigger sent fans to maximum many times an hour (owner report,
/// 2026-11-18). Only two critical samples in a row act at once. Once engaged, it raises fans in steps above whatever the
/// request wants, rather than jumping straight to maximum, and takes the steps back once the heat has been gone for a while.
public struct ThermalSupervisor: Sendable {
    public struct Limits: Equatable, Sendable {
        /// CPU or GPU averaged over `window` at or above this engages.
        public var sustainedCPUGPU: Double
        /// Two CPU or GPU samples in a row at or above this engage at once, at full speed. One alone can be a stray reading.
        public var criticalCPUGPU: Double
        /// The CPU and GPU release this far below their sustained limit.
        public var recoveryCPUGPU = 8.0
        public var ssd = 75.0
        public var battery = 50.0
        /// SSD and battery release this far below their limit.
        public var recovery = 10.0
        public var window: TimeInterval = 10
        /// Each step adds `stepPercent` of the fan's range, this often, while the heat lasts and until fans are at maximum.
        public var stepInterval: TimeInterval = 5
        public var stepPercent = 25.0
        /// One step is taken back each time the averages have stayed below their limits for this long.
        public var calmInterval: TimeInterval = 30
        public var enabled: Bool
        /// On or off: averages at or above these hand fans back to macOS.
        public var backstopCPUGPU: Double
        public var backstopBattery = 55.0
        /// The last resort ends this far below the average that set it off.
        public var backstopRecovery = 10.0

        /// The owner's settings, clamped to what this chip allows. SSD and battery limits are not configurable.
        public init(_ protection: OverheatProtection? = nil, chip: ChipThermals = .conservative) {
            let value = (protection ?? chip.standard).clamped(for: chip)
            enabled = value.enabled
            sustainedCPUGPU = value.sustainedCelsius
            criticalCPUGPU = value.criticalCelsius
            backstopCPUGPU = chip.backstop
        }

        fileprivate func engages(_ source: Source) -> Double {
            switch source {
            case .cpu, .gpu: sustainedCPUGPU
            case .ssd: ssd
            case .battery: battery
            }
        }

        fileprivate func releases(_ source: Source) -> Double {
            switch source {
            case .cpu, .gpu: sustainedCPUGPU - recoveryCPUGPU
            case .ssd, .battery: engages(source) - recovery
            }
        }

        fileprivate func handsBack(_ source: Source) -> Double {
            switch source {
            case .cpu, .gpu: backstopCPUGPU
            case .ssd: .infinity
            case .battery: backstopBattery
            }
        }
    }

    fileprivate enum Source: String, CaseIterable {
        case cpu = "CPU", gpu = "GPU", ssd = "SSD", battery = "Battery"
    }

    private struct Sample: Sendable {
        var time: TimeInterval
        var values: [Source: Double]
    }

    public private(set) var limits: Limits
    public private(set) var reason: String?
    /// Why fans must go back to macOS now. Nil otherwise.
    public private(set) var backstop: String?
    /// Percent of each fan's range added on top of what the request wants. 0 while not engaged, 100 when critical.
    public private(set) var boostPercent = 0.0
    private var samples: [Sample] = []
    /// What set protection off and has not cooled down yet. A battery that is merely warm must not hold on to it.
    private var engaged: Set<Source> = []
    private var criticalRuns: [Source: Int] = [:]
    private var steppedAt: TimeInterval = 0
    private var calmSince: TimeInterval?
    private var backstopSource: Source?

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    public var isOverriding: Bool { reason != nil }

    /// New limits keep the temperature history, so a change does not restart the averaging window.
    public mutating func configure(_ next: Limits) {
        guard next != limits else { return }
        limits = next
        release()
        criticalRuns = [:]
        backstop = nil
        backstopSource = nil
    }

    @discardableResult
    public mutating func update(summary: TemperatureSummary, now: TimeInterval) -> Bool {
        var values: [Source: Double] = [:]
        // Efficiency cores alone read far too cool, and would pull the average down.
        values[.cpu] = summary.coveredCPU
        values[.gpu] = summary.gpu
        values[.ssd] = summary.ssd
        values[.battery] = summary.battery
        // A new request is evaluated at once, just before or after a regular tick. The same reading seen twice is still one.
        let isNewReading = now - (samples.last?.time ?? -.infinity) >= 0.5
        samples.append(Sample(time: now, values: values))
        samples.removeAll { $0.time <= now - limits.window || $0.time > now }
        // An average needs most of a window behind it. Until then only the critical check can engage.
        let covered = (samples.first.map { now - $0.time } ?? 0) >= limits.window * 0.8
        let averages = averages()

        updateBackstop(averages, covered: covered)
        guard limits.enabled else { return false }

        for source in [Source.cpu, .gpu] where isNewReading {
            let isCritical = (values[source] ?? -.infinity) >= limits.criticalCPUGPU
            criticalRuns[source] = isCritical ? criticalRuns[source, default: 0] + 1 : 0
        }
        let critical = Source.allCases.filter { criticalRuns[$0, default: 0] >= 2 }
        let hot = covered ? Source.allCases.filter { (averages[$0] ?? -.infinity) >= limits.engages($0) } : []
        engaged = engaged.filter { (averages[$0] ?? -.infinity) >= limits.releases($0) }.union(critical).union(hot)

        if let source = critical.first {
            boostPercent = 100
            steppedAt = now
            calmSince = nil
            reason = "\(source.rawValue) reached \(Int(values[source] ?? limits.criticalCPUGPU)) °C"
        } else if let source = hot.first {
            if boostPercent == 0 || now - steppedAt >= limits.stepInterval {
                boostPercent = min(100, boostPercent + limits.stepPercent)
                steppedAt = now
            }
            calmSince = nil
            reason = "\(source.rawValue) averaged \(Int(averages[source] ?? 0)) °C for \(Int(limits.window)) s"
        } else if !engaged.isEmpty {
            let since = calmSince ?? now
            calmSince = since
            if now - since >= limits.calmInterval {
                boostPercent -= limits.stepPercent
                calmSince = now
                if boostPercent <= 0 { release() }
            }
        } else {
            release()
        }
        return reason != nil
    }

    /// The request's percent with the boost added. Unchanged while not engaged.
    public func boosted(_ percent: Double) -> Double {
        guard isOverriding else { return percent }
        return min(100, percent + boostPercent)
    }

    /// Forgets everything seen, for a Mac that slept or fans that macOS had in the meantime.
    public mutating func reset() {
        self = ThermalSupervisor(limits: limits)
    }

    private mutating func updateBackstop(_ averages: [Source: Double], covered: Bool) {
        if covered, let source = Source.allCases.first(where: { (averages[$0] ?? -.infinity) >= limits.handsBack($0) }) {
            backstopSource = source
            backstop = "\(source.rawValue) averaged \(Int(averages[source] ?? 0)) °C for \(Int(limits.window)) s"
        } else if let source = backstopSource, (averages[source] ?? -.infinity) < limits.handsBack(source) - limits.backstopRecovery {
            backstopSource = nil
            backstop = nil
        }
    }

    private mutating func release() {
        reason = nil
        engaged = []
        boostPercent = 0
        calmSince = nil
    }

    private func averages() -> [Source: Double] {
        var result: [Source: Double] = [:]
        for source in Source.allCases {
            let values = samples.compactMap { $0.values[source] }
            if !values.isEmpty { result[source] = values.reduce(0, +) / Double(values.count) }
        }
        return result
    }
}
