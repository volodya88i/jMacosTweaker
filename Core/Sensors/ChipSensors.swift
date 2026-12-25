import Foundation

/// The SMC temperature keys whose place on the die is known for one chip.
///
/// Apple publishes no list, and the same key means different things on different chips: `Tp0*` is the second half of the
/// performance cores on one and the super cores on the next. So a key gets a core type only where somebody loaded one
/// cluster at a time and watched it follow. Everything else stays unnamed.
///
/// Each sensor site has up to three keys in a row: the temperature, the same plus a fixed offset, and an estimate of the
/// hottest spot next to it, 10 to 25 °C higher under load. All three count for the hottest value, but only the first is a
/// temperature an average may use. In the table, `Tp00/01/02` is one site with its keys in that order.
///
/// Sources, unless a line says otherwise: device tree files of the Asahi and Aurora Linux projects, which name the load
/// test behind each list (github.com/aurora-silicon/linux, commit 72fae0a, arch/arm64/boot/dts/apple).
public struct ChipSensors: Sendable {
    struct Key: Hashable, Sendable {
        let group: SensorGroup
        /// False for the offset and hotspot keys of a site.
        let isReading: Bool
    }

    let keys: [String: Key]
    /// Whether `TCMz` and `TCMb` mean what they mean on every M chip looked at so far: the hottest hotspot key and the
    /// hottest offset key over all clusters. On the MacBook Neo (A18 Pro) one source calls `TCMz` the charger.
    let trustsMaximum: Bool

    init(_ chip: String) {
        trustsMaximum = chip.hasPrefix("Apple M")
        var keys: [String: Key] = [:]
        for (group, sites) in Self.table[chip] ?? [:] {
            for site in sites.split(whereSeparator: \.isWhitespace) {
                let parts = site.split(separator: "/")
                for (index, part) in parts.enumerated() {
                    let key = index == 0 ? String(part) : String(site.prefix(2)) + part
                    keys[key] = Key(group: group, isReading: index == 0)
                }
            }
        }
        self.keys = keys
    }

    /// This Mac's chip, for example "Apple M4 Pro".
    public static let current = ChipSensors(SystemFacts.text("machdep.cpu.brand_string") ?? "")

    public func knows(_ group: SensorGroup) -> Bool {
        keys.values.contains { $0.group == group }
    }

    private static let table: [String: [SensorGroup: String]] = [
        // t8103-j313.dts: per-core load tests. Here a site has a, b (offset) and z (hotspot). The GPU keys were checked
        // on the M1 Pro and Max only.
        "Apple M1": [
            .cpuEfficiency: "Te0a/0b/0z Te3a/3b/3z",
            .cpuPerformance: "Tp2a/2b/2z Tp3a/3b/3z Tp4a/4b/4z Tp5a/5b/5z Tp7a/7b/7z Tp8a/8b/8z Tp9a/9b/9z",
            .gpu: "Tg04/05 Tg0C/0D"
        ],
        "Apple M1 Pro": m1Pro,
        "Apple M1 Max": m1Pro,
        // t8112-hwmon.dtsi.
        "Apple M2": [
            .cpuEfficiency: "Te04/05/06",
            .cpuPerformance: "Tp00/01/02 Tp04/05/06 Tp08/09/0A Tp0C/0D/0E Tp0a/0b/0c Tp0e/0f/0g Tp0i/0j/0k Tp0m/0n/0o Tp0q/0r/0s",
            .gpu: "Tg0e/0f Tg0m/0n Tg0q/0r"
        ],
        "Apple M2 Pro": m2Pro,
        "Apple M2 Max": m2Pro,
        // t8122.dtsi. On the M3 family only the offset keys were tested, so its averages read about 7 °C high.
        "Apple M3": [.cpuEfficiency: "Te05 Te0P", .cpuPerformance: "Tp05 Tp0L Tp0b Tp0r"],
        // t6030.dtsi. `Tf*` covers GPU and fabric; the load test behind it was on the M3 Max.
        "Apple M3 Pro": [
            .cpuEfficiency: "Te05 Te0H Te0P",
            .cpuPerformance: "Tp0V Tp0b Tp1J Tp1R Tp0h Tp0n",
            .gpu: "Tf14 Tf18 Tf19 Tf1A Tf24 Tf28 Tf29"
        ],
        // t6031.dtsi, without the keys it names as stuck at their peak.
        "Apple M3 Max": [
            .cpuEfficiency: "Te05 Te0L Te0P Te0S",
            .cpuPerformance: "Tp0V Tp0b Tp1J Tp1R Tp0h Tp0n Tp2A Tp2I Tp2Q Tp2Y Tp34 Tp3C",
            .gpu: "Tf04 Tf09 Tf14 Tf18 Tf19 Tf1A Tf1B Tf24 Tf28 Tf29 Tf2A Tf2B Tf34 Tf44"
        ],
        // t8132-j604-hwmon-rails.dtsi for the triplets. The GPU keys are those whose names were checked on the M4 Pro
        // and Max.
        "Apple M4": [
            .cpuEfficiency: "Te04/05/06 Te08/09/0A Te0G/0H/0I Te0R/0S/0T",
            .cpuPerformance: """
                Tp00/01/02 Tp04/05/06 Tp08/09/0A Tp0C/0D/0E Tp0U/0V/0W Tp0X/0Y/0Z Tp0a/0b/0c Tp0d/0e/0f
                Tp1A/1B/1C Tp1E/1F/1G Tp1Q/1R/1S
                """,
            .gpu: "Tg0K/0L Tg0d/0e Tg0j/0k"
        ],
        // Checked on Mac16,8, 2026-12-25, and t604x-j614-j616.dtsi. The first cluster is `Tp0*`, the second `Tp1*` and
        // `Tp2*`; each shows placeholders while it sleeps.
        "Apple M4 Pro": m4Pro.merging([.gpu: m4ProGPU]) { $1 },
        // t6041-j614c-j616c.dtsi tested the GPU keys and the maximum of each cluster. The single core keys carry the
        // names tested on the M4 Pro, which has the same clusters. Most of the eleven further GPU keys include the offset
        // and the file does not say which, so none of them counts as a reading.
        "Apple M4 Max": m4Pro.merging([.gpu: m4ProGPU + "/22/2I/2Q/2Y/2g/2o/34/3K/3a/3i/3q"]) { $1 },
        // t8142-hwmon.dtsi. The GPU keys come from macOS's own sensor group there.
        "Apple M5": [
            .cpuEfficiency: "Te04 Te08 Te0C Te0R",
            .cpuSuper: "Tp00 Tp04 Tp0C Tp0G Tp0O Tp0R Tp0X Tp0a Tp0p Tp0u Tp0y Tp12 Tp16 Tp1E",
            .gpu: "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g"
        ],
        "Apple M5 Pro": m5Pro,
        "Apple M5 Max": m5Pro,
        // t8152-j804.dts names the efficiency cores, and says of `Tp*` only that they are super or performance cores.
        "Apple M6": [
            .cpuEfficiency: "Te07 Te08 Te09 Te0c Te0e Te0f Te0g Te0h Te0i",
            .cpu: """
                Tp05 Tp07 Tp09 Tp0A Tp0E Tp0G Tp0I Tp0L Tp0b Tp0d Tp0g Tp0j Tp0m Tp0o Tp0r Tp0t Tp0u Tp0w Tp0x Tp0y Tp0z
                """
        ],
        // MacBook Neo, t8140-j700.dts. `Tp0t` is left out: it follows the GPU.
        "Apple A18 Pro": [.cpuEfficiency: "Te05 Te0S", .cpuPerformance: "Tp01 Tp05 Tp09 Tp0D"]
    ]

    /// t600x-j314-j316.dtsi: one cluster loaded at a time.
    private static let m1Pro: [SensorGroup: String] = [
        .cpuEfficiency: "Te00/01/02",
        .cpuPerformance: """
            Tp00/01/02 Tp04/05/06 Tp08/09/0A Tp0C/0D/0E Tp0G/0H/0I
            Tp0K/0L/0M Tp0O/0P/0Q Tp0S/0T/0U Tp0W/0X/0Y Tp0a/0b/0c
            """,
        .gpu: "Tg04/05 Tg0C/0D"
    ]

    /// t6021-j414-j416-hwmon.dtsi: one cluster loaded at a time.
    private static let m2Pro: [SensorGroup: String] = [
        .cpuEfficiency: "Te04/05/06",
        .cpuPerformance: """
            Tp00/01/02 Tp04/05/06 Tp08/09/0A Tp0C/0D/0E Tp0W/0X/0Y Tp0a/0b/0c Tp0e/0f/0g Tp0i/0j/0k
            Tp1A/1B/1C Tp1E/1F/1G Tp1I/1J/1K Tp1M/1N/1O Tp1g/1h/1i Tp1k/1l/1m Tp1o/1p/1q Tp1s/1t/1u
            """,
        .gpu: "Tg0W/0X Tg0e/0f Tg0i/0j Tg1g/1h Tg1k/1l Tg2W/2X Tg2e/2f Tg3Y/3Z"
    ]

    private static let m4Pro: [SensorGroup: String] = [
        .cpuEfficiency: "Te04/05/06 Te0R/0S/0T",
        .cpuPerformance: """
            Tp00/01/02 Tp04/05/06 Tp08/09/0A Tp0C/0D/0E Tp0G/0H/0I Tp0K/0L/0M Tp0O/0P/0Q Tp0S/0T/0U Tp0W/0X/0Y Tp0a/0b/0c
            Tp0d/0e/0f Tp0g/0i/0k Tp0l/0m/0n Tp0o/0q/0t Tp0u/0v/0w
            Tp1i/1j/1k Tp1m/1n/1o Tp1q/1t/1u Tp1v/1w/1x Tp1y/1z/20 Tp21/22/23 Tp24/25/26 Tp27/28/29 Tp2A/2B/2C Tp2D/2E/2G
            Tp2I/2J/2K Tp2L/2M/2N Tp2O/2Q/2R Tp2S/2T/2U Tp2V/2W/2X
            """
    ]

    private static let m4ProGPU = "Tg04/05 Tg0K/0L Tg0R/0S Tg0X/0Y Tg0d/0e Tg0j/0k Tg0y/0z Tg1E/1F Tg1U/1V Tg1c/1d Tg1k/1l"

    /// t6050-j714c.dts: one core loaded at a time. These chips have no efficiency cores.
    private static let m5Pro: [SensorGroup: String] = [
        .cpuPerformance: "Tm00 Tm0C Tm0O Tm0X Tm0g Tm0p Tm1M Tm1Y Tm1k Tm1x Tm29 Tm2L",
        .cpuSuper: "Tp00 Tp0C Tp0O Tp0X Tp0g Tp0p",
        .gpu: "TVDG"
    ]
}
