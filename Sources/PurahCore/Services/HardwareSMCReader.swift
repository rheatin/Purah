import Foundation
import PurahSMC

/// Best-effort thermal sensors and fan specifications through AppleSMC.
///
/// Discovers scalar CPU (`Tp*`, `TPD*`, `TC0P`, `TC0D`) and GPU (`Tg*`, `TG0P`,
/// `TG0D`) thermal keys dynamically once per process launch so newer Apple
/// Silicon generations (such as M5 Pro / `Mac17,8`) work without hardcoded key
/// tables, falling back to legacy lists only if `#KEY` enumeration fails.
enum HardwareSMCReader {
    struct DiscoveredSensors: Sendable {
        let cpuKeys: [String]
        let gpuKeys: [String]
        let fanCount: Int
        let fanMinRPM: Int?
        let fanMaxRPM: Int?
    }

    private static let legacyCPUKeys = [
        "Tp01", "Tp05", "Tp09", "Tp0A", "Tp0g", "Tp0o",
        "TPDX", "TPD0", "TC0P", "TC0D"
    ]
    private static let legacyGPUKeys = [
        "Tg0e", "Tg0f", "Tg0m", "Tg0n", "Tg0q", "Tg0r",
        "TG0P", "TG0D"
    ]
    private static let legacyFanKeys = ["F0Ac", "F1Ac"]

    /// Supported scalar thermal FourCCs: `flt `, `sp78`, `fpe2`.
    /// Non-scalar keys such as `ioft` (`TG0B`) are automatically skipped.
    private static let scalarThermalTypes: Set<UInt32> = [
        0x666c7420, // flt
        0x73703738, // sp78
        0x66706532  // fpe2
    ]

    private static let maxKeysPerFamily = 24

    static let discoveredSensors: DiscoveredSensors = discoverSensors()

    static func thermalReadings() -> (
        cpu: Double?,
        gpu: Double?,
        fanRPM: Int?,
        fanCount: Int,
        fanMinRPM: Int?,
        fanMaxRPM: Int?
    ) {
        let sensors = discoveredSensors
        let cpu = hottest(sensors.cpuKeys)
        let gpu = hottest(sensors.gpuKeys)
        let fanKeys = sensors.fanCount > 0
            ? (0..<sensors.fanCount).map { "F\($0)Ac" }
            : legacyFanKeys
        let fan = fanKeys.compactMap(read).max()
        return (
            cpu,
            gpu,
            fan.map { Int($0.rounded()) },
            sensors.fanCount,
            sensors.fanMinRPM,
            sensors.fanMaxRPM
        )
    }

    private static func discoverSensors() -> DiscoveredSensors {
        var cpuCandidates: [String] = []
        var gpuCandidates: [String] = []

        var keyCount: UInt32 = 0
        if purah_smc_get_key_count(&keyCount) == 1, keyCount > 0, keyCount < 16_384 {
            var keyBuffer = [CChar](repeating: 0, count: 5)
            for index in 0..<keyCount {
                guard purah_smc_get_key_at_index(index, &keyBuffer, nil, nil) == 1 else {
                    continue
                }
                let key = keyBuffer.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "" }
                    return String(cString: base)
                }
                guard key.count == 4 else { continue }

                let isCPU = key.hasPrefix("Tp") || key.hasPrefix("TPD") || key == "TC0P" || key == "TC0D"
                let isGPU = key.hasPrefix("Tg") || key == "TG0P" || key == "TG0D"
                guard isCPU || isGPU else { continue }

                var dataType: UInt32 = 0
                var dataSize: UInt8 = 0
                let hasInfo = key.withCString { pointer in
                    purah_smc_get_key_info(pointer, &dataType, &dataSize) == 1
                }
                guard hasInfo, scalarThermalTypes.contains(dataType) else { continue }
                guard let sample = read(key), sample > 1, sample < 150 else { continue }

                if isCPU {
                    cpuCandidates.append(key)
                } else if isGPU {
                    gpuCandidates.append(key)
                }
            }
        }

        let cpuKeys = cpuCandidates.isEmpty
            ? legacyCPUKeys
            : selectRepresentativeKeys(cpuCandidates.sorted(), limit: maxKeysPerFamily)
        let gpuKeys = gpuCandidates.isEmpty
            ? legacyGPUKeys
            : selectRepresentativeKeys(gpuCandidates.sorted(), limit: maxKeysPerFamily)

        let rawFanCount = read("FNum").map { Int($0.rounded()) } ?? 0
        let fanCount = min(max(rawFanCount, 0), 8)
        var fanMins: [Double] = []
        var fanMaxes: [Double] = []
        if fanCount > 0 {
            for index in 0..<fanCount {
                if let minRPM = read("F\(index)Mn"), minRPM >= 0 {
                    fanMins.append(minRPM)
                }
                if let maxRPM = read("F\(index)Mx"), maxRPM > 0 {
                    fanMaxes.append(maxRPM)
                }
            }
        }

        return DiscoveredSensors(
            cpuKeys: cpuKeys,
            gpuKeys: gpuKeys,
            fanCount: fanCount,
            fanMinRPM: fanMins.min().map { Int($0.rounded()) },
            fanMaxRPM: fanMaxes.max().map { Int($0.rounded()) }
        )
    }

    static func selectRepresentativeKeys(_ sortedKeys: [String], limit: Int) -> [String] {
        guard limit > 0, sortedKeys.count > limit else { return sortedKeys }
        if limit == 1 { return [sortedKeys[0]] }
        var selected: [String] = []
        selected.reserveCapacity(limit)
        let lastIndex = sortedKeys.count - 1
        for step in 0..<limit {
            let idx = Int((Double(step) * Double(lastIndex) / Double(limit - 1)).rounded())
            selected.append(sortedKeys[min(max(idx, 0), lastIndex)])
        }
        return selected
    }

    private static func hottest(_ keys: [String]) -> Double? {
        let readings = keys.compactMap(read).filter { $0 > 1 && $0 < 150 }
        return readings.max()
    }

    private static func read(_ key: String) -> Double? {
        var value = 0.0
        let success = key.withCString { pointer in
            purah_smc_read_number(pointer, &value)
        }
        guard success == 1, value.isFinite else { return nil }
        return value
    }
}
