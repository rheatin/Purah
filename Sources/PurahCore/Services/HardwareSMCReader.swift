import Foundation
import Darwin
import PurahSMC

public enum HardwareSMCReader {
    struct DiscoveredSensors: Sendable {
        let hasLiveSMCHardware: Bool
        let cpuKeys: [String]
        let gpuKeys: [String]
        let fanCount: Int
        let fanMinRPM: Int?
        let fanMaxRPM: Int?
    }

    /// True when executing inside a hypervisor/VM (e.g., Apple Virtualization
    /// Framework on headless CI runners) where bare-metal AppleSMC thermal and
    /// fan keys are absent.
    static let isRunningInVirtualMachine: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.hv_vmm_present", &value, &size, nil, 0) == 0 else {
            return false
        }
        return value == 1
    }()

    static var hasLiveSMCHardware: Bool {
        discoveredSensors.hasLiveSMCHardware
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

    private static func fourCC(_ code: StaticString) -> UInt32 {
        precondition(code.utf8CodeUnitCount == 4)
        return code.withUTF8Buffer { buffer in
            (UInt32(buffer[0]) << 24)
                | (UInt32(buffer[1]) << 16)
                | (UInt32(buffer[2]) << 8)
                | UInt32(buffer[3])
        }
    }

    private static let scalarThermalTypes: Set<UInt32> = [
        fourCC("flt "),
        fourCC("sp78"),
        fourCC("fpe2")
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
        let hasLiveHardware = purah_smc_get_key_count(&keyCount) == 1 && keyCount > 0 && keyCount < 16_384
        if hasLiveHardware {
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
            hasLiveSMCHardware: hasLiveHardware,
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

    public static let smcWriteAttributeMask: UInt8 = SMCHelperConstants.smcWriteAttributeMask

    public static func isKeyWritable(attributes: UInt8) -> Bool {
        SMCHardwareSafetyPolicy.isKeyWritable(attributes: attributes)
    }

    private static let cachedChargeControlCapability: SMCChargeControlCapability = probeChargeControlCapability()

    public static func chargeControlCapability() -> SMCChargeControlCapability {
        cachedChargeControlCapability
    }

    public static func supportsWritableChargeControl() -> Bool {
        cachedChargeControlCapability != .unsupported
    }

    private static func isWritableKey(_ key: String, allowedSizes: Set<UInt8>) -> Bool {
        var type: UInt32 = 0
        var size: UInt8 = 0
        var attrs: UInt8 = 0
        let ok = key.withCString {
            purah_smc_get_key_info_with_attrs($0, &type, &size, &attrs) == 1
        }
        return ok && allowedSizes.contains(size) && isKeyWritable(attributes: attrs)
    }

    private static func probeChargeControlCapability() -> SMCChargeControlCapability {
        if isWritableKey("CHLS", allowedSizes: [1, 2]) { return .fullRange }
        if isWritableKey("CHLT", allowedSizes: [1, 2, 3, 4]) { return .fullRange }
        if isWritableKey("B0UC", allowedSizes: [2]) { return .fullRange }
        if isWritableKey("CHTE", allowedSizes: [4]) { return .fullRange }
        if isWritableKey("CH0B", allowedSizes: [1]) && isWritableKey("CH0C", allowedSizes: [1]) {
            return .fullRange
        }
        if isWritableKey("CH0J", allowedSizes: [1, 4]) { return .fullRange }
        if isWritableKey("CHWA", allowedSizes: [1]) { return .fixed80PercentOnly }
        return .unsupported
    }

    private static let chargeLimitKeys = [
        "CHLT", "CHLS", "B0UC", "BMSC", "CHWA"
    ]

    public static func decodeChargeLimitPercent(key: String, bytes: [UInt8]) -> Int? {
        SMCHardwareSafetyPolicy.decodeChargeLimitPercent(key: key, bytes: bytes)
    }

    public static func readChargeLimitPercent() -> Int? {
        for key in chargeLimitKeys {
            var raw = [UInt8](repeating: 0, count: 8)
            var outLength: UInt8 = 0
            let ok = key.withCString { keyPtr in
                raw.withUnsafeMutableBytes { buffer in
                    guard let base = buffer.baseAddress else { return false }
                    return purah_smc_read_raw(keyPtr, base, UInt8(buffer.count), &outLength) == 1
                }
            }
            guard ok, outLength > 0 else { continue }
            let slice = Array(raw.prefix(Int(outLength)))
            if let decoded = decodeChargeLimitPercent(key: key, bytes: slice) {
                return decoded
            }
        }
        return nil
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
