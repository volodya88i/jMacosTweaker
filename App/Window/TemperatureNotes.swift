import Core
import SwiftUI

extension SensorsModel {
    /// What this Mac does not report, one sentence each. Empty until the first reading is in.
    var gaps: [String] {
        summary.map { Self.gaps(summary: $0, descriptors: descriptors, chip: .current, isVirtual: SystemFacts.isVirtualMachine) } ?? []
    }

    /// Sensors that only sleep are not missing.
    static func gaps(summary: TemperatureSummary, descriptors: [SensorDescriptor], chip: ChipSensors, isVirtual: Bool) -> [String] {
        guard !descriptors.isEmpty else {
            return [isVirtual
                ? String(localized: "A virtual Mac has no temperature sensors.")
                : String(localized: "This Mac reports no temperatures this app knows.")]
        }
        var result: [String] = []
        if summary.cpuHottest == nil, !summary.coversCPU { result.append(String(localized: "This Mac reports no CPU temperature this app knows.")) }
        if summary.gpu == nil, !chip.knows(.gpu), !descriptors.contains(where: { $0.group == .gpu }) {
            result.append(String(localized: "This Mac reports no GPU temperature this app knows."))
        }
        return result
    }
}

/// Below the temperature rows: what stands in for a row that has no value.
struct TemperatureNotes: View {
    let context: AppContext

    var body: some View {
        let sensors = context.store.sensors
        if let summary = sensors.summary {
            if summary.cpuHottest == nil, let bound = summary.value(for: .cpuHottest) {
                // The cores sleep. The Mac says only that nothing on the chip is warmer than this.
                HStack(spacing: 10) {
                    Circle().fill(TemperatureChart.color(.cpu)).frame(width: 7, height: 7)
                    Text("CPU hottest")
                    Spacer(minLength: 0)
                    Text("\(Format.temperature(bound, unit: context.unit)) or cooler").monospacedDigit().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            ForEach(sensors.gaps, id: \.self) { gap in
                Text(gap).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text("Waiting for sensors…").foregroundStyle(.secondary)
        }
    }
}
