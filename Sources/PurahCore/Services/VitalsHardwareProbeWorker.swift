// Sources/PurahCore/Services/VitalsHardwareProbeWorker.swift
import Foundation
import Darwin
import IOKit
import IOKit.ps

public struct VitalsCPUBreakdownReading: Sendable, Equatable {
    public let totalUsage: Double
    public let userUsage: Double
    public let sysUsage: Double
    public let idleUsage: Double
    public let coreUsages: [Double]

    public init(
        totalUsage: Double,
        userUsage: Double,
        sysUsage: Double,
        idleUsage: Double,
        coreUsages: [Double]
    ) {
        self.totalUsage = totalUsage
        self.userUsage = userUsage
        self.sysUsage = sysUsage
        self.idleUsage = idleUsage
        self.coreUsages = coreUsages
    }
}

public struct VitalsLoadAverageReading: Sendable, Equatable {
    public let load1m: Double
    public let load5m: Double
    public let load15m: Double

    public init(load1m: Double, load5m: Double, load15m: Double) {
        self.load1m = load1m
        self.load5m = load5m
        self.load15m = load15m
    }
}

public struct VitalsGPUReading: Sendable, Equatable {
    public let device: Double
    public let renderer: Double
    public let tiler: Double
    public let memoryInUseMB: Double
    public let coreCount: Int

    public init(
        device: Double,
        renderer: Double,
        tiler: Double,
        memoryInUseMB: Double,
        coreCount: Int
    ) {
        self.device = device
        self.renderer = renderer
        self.tiler = tiler
        self.memoryInUseMB = memoryInUseMB
        self.coreCount = coreCount
    }
}

public struct VitalsMemoryReading: Sendable, Equatable {
    public let usage: Double
    public let usedGB: Double
    public let totalGB: Double
    public let appGB: Double
    public let wiredGB: Double
    public let compressedGB: Double
    public let swapUsedMB: Double
    public let pressureLevel: String
    public let activeGB: Double
    public let cachedGB: Double
    public let freeGB: Double
    public let swapTotalMB: Double

    public init(
        usage: Double,
        usedGB: Double,
        totalGB: Double,
        appGB: Double,
        wiredGB: Double,
        compressedGB: Double,
        swapUsedMB: Double,
        pressureLevel: String,
        activeGB: Double,
        cachedGB: Double,
        freeGB: Double,
        swapTotalMB: Double
    ) {
        self.usage = usage
        self.usedGB = usedGB
        self.totalGB = totalGB
        self.appGB = appGB
        self.wiredGB = wiredGB
        self.compressedGB = compressedGB
        self.swapUsedMB = swapUsedMB
        self.pressureLevel = pressureLevel
        self.activeGB = activeGB
        self.cachedGB = cachedGB
        self.freeGB = freeGB
        self.swapTotalMB = swapTotalMB
    }
}

public struct VitalsDiskSpaceReading: Sendable, Equatable {
    public let freeGB: Double
    public let totalGB: Double

    public init(freeGB: Double, totalGB: Double) {
        self.freeGB = freeGB
        self.totalGB = totalGB
    }
}

public struct VitalsDiskIOReading: Sendable, Equatable {
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let readTotalGB: Double
    public let writeTotalGB: Double

    public init(
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        readTotalGB: Double,
        writeTotalGB: Double
    ) {
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
        self.readTotalGB = readTotalGB
        self.writeTotalGB = writeTotalGB
    }
}

public struct VitalsBatteryReading: Sendable, Equatable {
    public let level: Int
    public let isCharging: Bool
    public let source: String
    public let healthPercent: Int
    public let cycleCount: Int
    public let temperatureCelsius: Double
    public let isPresent: Bool
    public let voltageVolts: Double
    public let chargeWatts: Double
    public let timeRemainingMinutes: Int?
    public let condition: String
    public let systemWatts: Double
    public let systemVolts: Double
    public let systemAmps: Double
    public let adapterWatts: Double
    public let maxCapacityMAh: Double
    public let designCapacityMAh: Double
    public let hardwareChargeLimitPercent: Int?

    public init(
        level: Int,
        isCharging: Bool,
        source: String,
        healthPercent: Int,
        cycleCount: Int,
        temperatureCelsius: Double,
        isPresent: Bool,
        voltageVolts: Double,
        chargeWatts: Double,
        timeRemainingMinutes: Int?,
        condition: String,
        systemWatts: Double,
        systemVolts: Double,
        systemAmps: Double,
        adapterWatts: Double,
        maxCapacityMAh: Double,
        designCapacityMAh: Double,
        hardwareChargeLimitPercent: Int?
    ) {
        self.level = level
        self.isCharging = isCharging
        self.source = source
        self.healthPercent = healthPercent
        self.cycleCount = cycleCount
        self.temperatureCelsius = temperatureCelsius
        self.isPresent = isPresent
        self.voltageVolts = voltageVolts
        self.chargeWatts = chargeWatts
        self.timeRemainingMinutes = timeRemainingMinutes
        self.condition = condition
        self.systemWatts = systemWatts
        self.systemVolts = systemVolts
        self.systemAmps = systemAmps
        self.adapterWatts = adapterWatts
        self.maxCapacityMAh = maxCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.hardwareChargeLimitPercent = hardwareChargeLimitPercent
    }
}

public struct VitalsNetworkReading: Sendable, Equatable {
    public let down: Double
    public let up: Double
    public let totalReceivedGB: Double
    public let totalSentGB: Double
    public let interfaceName: String
    public let localIP: String
    public let activeVPNInterface: String?

    public init(
        down: Double,
        up: Double,
        totalReceivedGB: Double,
        totalSentGB: Double,
        interfaceName: String,
        localIP: String,
        activeVPNInterface: String?
    ) {
        self.down = down
        self.up = up
        self.totalReceivedGB = totalReceivedGB
        self.totalSentGB = totalSentGB
        self.interfaceName = interfaceName
        self.localIP = localIP
        self.activeVPNInterface = activeVPNInterface
    }
}

public struct VitalsThermalSensorReading: Sendable, Equatable {
    public let cpu: Double?
    public let gpu: Double?
    public let fanRPM: Int?
    public let fanCount: Int
    public let fanMinRPM: Int?
    public let fanMaxRPM: Int?

    public init(
        cpu: Double?,
        gpu: Double?,
        fanRPM: Int?,
        fanCount: Int,
        fanMinRPM: Int?,
        fanMaxRPM: Int?
    ) {
        self.cpu = cpu
        self.gpu = gpu
        self.fanRPM = fanRPM
        self.fanCount = fanCount
        self.fanMinRPM = fanMinRPM
        self.fanMaxRPM = fanMaxRPM
    }
}

public struct VitalsWiFiLinkReading: Sendable, Equatable {
    public let ssid: String
    public let rssi: Int
    public let transmitRateMbps: Double
    public let channel: Int
    public let band: String

    public init(
        ssid: String = "",
        rssi: Int = 0,
        transmitRateMbps: Double = 0,
        channel: Int = 0,
        band: String = ""
    ) {
        self.ssid = ssid
        self.rssi = rssi
        self.transmitRateMbps = transmitRateMbps
        self.channel = channel
        self.band = band
    }
}

public struct HardwareVitalsProbeOptions: Sendable, Equatable {
    public let includeGPU: Bool
    public let includeDrawerTelemetry: Bool
    public let includeBattery: Bool
    public let includeDiskSpace: Bool
    public let useLiveDiskIO: Bool
    public let useLiveBattery: Bool

    public init(
        includeGPU: Bool,
        includeDrawerTelemetry: Bool,
        includeBattery: Bool,
        includeDiskSpace: Bool = true,
        useLiveDiskIO: Bool = true,
        useLiveBattery: Bool = true
    ) {
        self.includeGPU = includeGPU
        self.includeDrawerTelemetry = includeDrawerTelemetry
        self.includeBattery = includeBattery
        self.includeDiskSpace = includeDiskSpace
        self.useLiveDiskIO = useLiveDiskIO
        self.useLiveBattery = useLiveBattery
    }
}

/// Immutable, `Sendable` telemetry snapshot produced off `@MainActor` by
/// `VitalsHardwareProbeWorker` and applied in a single fast state swap on
/// `@MainActor` `HardwareVitalsService`.
public struct HardwareVitalsProbeSnapshot: Sendable {
    public let sampledAt: Date
    public let cpu: VitalsCPUBreakdownReading
    public let loads: VitalsLoadAverageReading
    public let gpu: VitalsGPUReading?
    public let memory: VitalsMemoryReading
    public let diskSpace: VitalsDiskSpaceReading
    public let diskIO: VitalsDiskIOReading?
    public let battery: VitalsBatteryReading?
    public let network: VitalsNetworkReading
    public let thermalStateLabel: String
    public let sensors: VitalsThermalSensorReading?
    public let wifiLink: VitalsWiFiLinkReading?
    public let systemUptimeSeconds: Double

    public init(
        sampledAt: Date,
        cpu: VitalsCPUBreakdownReading,
        loads: VitalsLoadAverageReading,
        gpu: VitalsGPUReading?,
        memory: VitalsMemoryReading,
        diskSpace: VitalsDiskSpaceReading,
        diskIO: VitalsDiskIOReading?,
        battery: VitalsBatteryReading?,
        network: VitalsNetworkReading,
        thermalStateLabel: String,
        sensors: VitalsThermalSensorReading?,
        wifiLink: VitalsWiFiLinkReading?,
        systemUptimeSeconds: Double
    ) {
        self.sampledAt = sampledAt
        self.cpu = cpu
        self.loads = loads
        self.gpu = gpu
        self.memory = memory
        self.diskSpace = diskSpace
        self.diskIO = diskIO
        self.battery = battery
        self.network = network
        self.thermalStateLabel = thermalStateLabel
        self.sensors = sensors
        self.wifiLink = wifiLink
        self.systemUptimeSeconds = systemUptimeSeconds
    }
}

/// Thread-safe Mach/IOKit/SMC/CoreWLAN kernel probe state shared between the
/// off-main `VitalsHardwareProbeWorker` actor and synchronous legacy readers.
/// Locks protect only the tiny counter-delta swaps — never held across IOKit,
/// Mach, SMC, or CoreWLAN calls.
final class VitalsProbeKernelState: @unchecked Sendable {
    private let lock = NSLock()
    private let hostPort: mach_port_t = mach_host_self()
    private var previousCpuInfo: processor_info_array_t?
    private var previousCpuInfoCount: mach_msg_type_number_t = 0
    private var previousNetworkInBytes: UInt64?
    private var previousNetworkOutBytes: UInt64?
    private var previousNetworkTimestamp: Date?
    private var previousDiskReadBytes: UInt64?
    private var previousDiskWriteBytes: UInt64?
    private var previousDiskTimestamp: Date?

    deinit {
        if let prev = previousCpuInfo {
            let byteSize = vm_size_t(previousCpuInfoCount * mach_msg_type_number_t(MemoryLayout<integer_t>.stride))
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), byteSize)
        }
        mach_port_deallocate(mach_task_self_, hostPort)
    }

    func collectSnapshot(options: HardwareVitalsProbeOptions) -> HardwareVitalsProbeSnapshot {
        let cpu = readCPUBreakdown()
        let loads = readLoadAverages()
        let gpu = options.includeGPU ? readGPUUsageDetailed() : nil
        let memory = readMemoryBreakdown()
        let diskSpace: VitalsDiskSpaceReading = options.includeDiskSpace
            ? readDiskSpace()
            : VitalsDiskSpaceReading(freeGB: 0.0, totalGB: 0.0)
        let diskIO: VitalsDiskIOReading? = (options.includeDrawerTelemetry && options.useLiveDiskIO)
            ? readDiskIOThroughput()
            : nil
        let battery: VitalsBatteryReading? = (options.includeBattery && options.useLiveBattery)
            ? readBatteryInfo()
            : nil
        let network = readNetworkThroughputDetailed()
        let thermalStateLabel = readThermalStateLabel()
        let sensors: VitalsThermalSensorReading? = options.includeDrawerTelemetry
            ? readThermalSensors()
            : nil
        let wifiLink: VitalsWiFiLinkReading? = options.includeDrawerTelemetry
            ? VitalsWiFiService.readCurrentLink()
            : nil

        return HardwareVitalsProbeSnapshot(
            sampledAt: Date(),
            cpu: cpu,
            loads: loads,
            gpu: gpu,
            memory: memory,
            diskSpace: diskSpace,
            diskIO: diskIO,
            battery: battery,
            network: network,
            thermalStateLabel: thermalStateLabel,
            sensors: sensors,
            wifiLink: wifiLink,
            systemUptimeSeconds: ProcessInfo.processInfo.systemUptime
        )
    }

    func readThermalSensors() -> VitalsThermalSensorReading {
        let raw = HardwareSMCReader.thermalReadings()
        return VitalsThermalSensorReading(
            cpu: raw.cpu,
            gpu: raw.gpu,
            fanRPM: raw.fanRPM,
            fanCount: raw.fanCount,
            fanMinRPM: raw.fanMinRPM,
            fanMaxRPM: raw.fanMaxRPM
        )
    }

    func readLoadAverages() -> VitalsLoadAverageReading {
        var loads = [Double](repeating: 0.0, count: 3)
        let count = getloadavg(&loads, 3)
        guard count == 3 else {
            return VitalsLoadAverageReading(load1m: 1.0, load5m: 1.0, load15m: 1.0)
        }
        return VitalsLoadAverageReading(
            load1m: max(loads[0], 0.0),
            load5m: max(loads[1], 0.0),
            load15m: max(loads[2], 0.0)
        )
    }

    func readThermalStateLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Nominal"
        }
    }

    func readDiskSpace() -> VitalsDiskSpaceReading {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/") else {
            return VitalsDiskSpaceReading(freeGB: 256.0, totalGB: 512.0)
        }
        let total = (attrs[.systemSize] as? Int64) ?? 0
        let free = (attrs[.systemFreeSize] as? Int64) ?? 0
        let totalGB = Double(total) / 1_000_000_000.0
        let freeGB = Double(free) / 1_000_000_000.0
        return VitalsDiskSpaceReading(freeGB: freeGB, totalGB: totalGB)
    }

    func readDiskIOThroughput() -> VitalsDiskIOReading {
        var iterator: io_iterator_t = 0
        let matchDict = IOServiceMatching("IOBlockStorageDriver")
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matchDict, &iterator)
        guard result == kIOReturnSuccess, iterator != 0 else {
            return VitalsDiskIOReading(
                readBytesPerSec: 0.0,
                writeBytesPerSec: 0.0,
                readTotalGB: 0.0,
                writeTotalGB: 0.0
            )
        }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let stats = dict["Statistics"] as? [String: Any] {
                if let r = stats["Bytes (Read)"] as? NSNumber {
                    totalRead += r.uint64Value
                }
                if let w = stats["Bytes (Write)"] as? NSNumber {
                    totalWrite += w.uint64Value
                }
            }
        }

        let now = Date()
        var readSpeed: Double = 0.0
        var writeSpeed: Double = 0.0

        lock.lock()
        if let prevRead = previousDiskReadBytes,
           let prevWrite = previousDiskWriteBytes,
           let prevTime = previousDiskTimestamp {
            let elapsed = now.timeIntervalSince(prevTime)
            if elapsed > 0.05 {
                let deltaRead = totalRead >= prevRead ? Double(totalRead - prevRead) : 0.0
                let deltaWrite = totalWrite >= prevWrite ? Double(totalWrite - prevWrite) : 0.0
                readSpeed = deltaRead / elapsed
                writeSpeed = deltaWrite / elapsed
            }
        }
        previousDiskReadBytes = totalRead
        previousDiskWriteBytes = totalWrite
        previousDiskTimestamp = now
        lock.unlock()

        return VitalsDiskIOReading(
            readBytesPerSec: max(readSpeed, 0.0),
            writeBytesPerSec: max(writeSpeed, 0.0),
            readTotalGB: Double(totalRead) / 1_073_741_824.0,
            writeTotalGB: Double(totalWrite) / 1_073_741_824.0
        )
    }

    func readBatteryInfo() -> VitalsBatteryReading {
        var level = 100
        var isCharging = false
        var sourceName = "AC Power"
        var isPresent = false
        var timeRemainingMinutes: Int?

        if let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                if let desc = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any] {
                    isPresent = desc[kIOPSCurrentCapacityKey as String] != nil
                    level = desc[kIOPSCurrentCapacityKey] as? Int ?? 100
                    isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false
                    let source = desc[kIOPSPowerSourceStateKey] as? String ?? "AC Power"
                    sourceName = (source == kIOPSACPowerValue) ? "AC Power" : "Battery"

                    let timeKey = isCharging
                        ? kIOPSTimeToFullChargeKey
                        : kIOPSTimeToEmptyKey
                    let minutes = (desc[timeKey as String] as? NSNumber)?.intValue
                        ?? (desc[timeKey as String] as? Int)
                    if let minutes, minutes > 0, minutes != 65535 {
                        timeRemainingMinutes = minutes
                    }
                    break
                }
            }
        }

        var cycleCount = 0
        var temperatureCelsius = 31.0
        var healthPercent = 100
        var voltageVolts = 0.0
        var chargeWatts = 0.0
        var maxCapacityMAh = 0.0
        var designCapacityMAh = 0.0
        var condition = "Normal"
        var systemWatts = 0.0
        var systemVolts = 0.0
        var systemAmps = 0.0
        var adapterWatts = 0.0

        var iterator: io_iterator_t = 0
        let matchDict = IOServiceMatching("AppleSmartBattery")
        let res = IOServiceGetMatchingServices(kIOMainPortDefault, matchDict, &iterator)
        if res == kIOReturnSuccess, iterator != 0 {
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }
                var props: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                   let dict = props?.takeRetainedValue() as? [String: Any] {
                    if let cycles = dict["CycleCount"] as? Int {
                        cycleCount = cycles
                    } else if let cycles = dict["CycleCount"] as? NSNumber {
                        cycleCount = cycles.intValue
                    }
                    if let rawTemp = dict["Temperature"] as? Double {
                        temperatureCelsius = rawTemp / 100.0
                    } else if let rawTemp = dict["Temperature"] as? NSNumber {
                        temperatureCelsius = rawTemp.doubleValue / 100.0
                    }
                    let maxCap = (dict["MaxCapacity"] as? NSNumber)?.doubleValue
                        ?? (dict["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                    let designCap = (dict["DesignCapacity"] as? NSNumber)?.doubleValue
                    if let capVal = maxCap, let designVal = designCap, designVal > 0 {
                        let calc = Int((capVal / designVal) * 100.0)
                        healthPercent = Swift.min(Swift.max(calc, 50), 100)
                    }

                    if let rawVoltage = (dict["Voltage"] as? NSNumber)?.doubleValue {
                        voltageVolts = rawVoltage / 1000.0
                    }
                    let amperage = (dict["Amperage"] as? NSNumber)?.doubleValue
                        ?? (dict["InstantAmperage"] as? NSNumber)?.doubleValue
                    if let amperage {
                        chargeWatts = amperage * voltageVolts / 1000.0
                    }

                    if let health = dict["BatteryHealth"] as? String, !health.isEmpty {
                        condition = health
                    }

                    let telemetry = dict["PowerTelemetryData"] as? [String: Any]
                    systemWatts = ((telemetry?["SystemPowerIn"] as? NSNumber)?.doubleValue ?? 0) / 1000.0
                    systemVolts = ((telemetry?["SystemVoltageIn"] as? NSNumber)?.doubleValue ?? 0) / 1000.0
                    systemAmps = ((telemetry?["SystemCurrentIn"] as? NSNumber)?.doubleValue ?? 0) / 1000.0

                    let adapter = dict["AdapterDetails"] as? [String: Any]
                    let ratedWatts = (adapter?["Watts"] as? NSNumber)?.doubleValue ?? 0
                    if ratedWatts > 0 {
                        adapterWatts = ratedWatts
                    } else {
                        let port = dict["PortControllerInfo"] as? [String: Any]
                        let maxMilliwatts = (port?["PortControllerMaxPower"] as? NSNumber)?.doubleValue ?? 0
                        adapterWatts = maxMilliwatts / 1000.0
                    }

                    let batteryData = dict["BatteryData"] as? [String: Any]
                    maxCapacityMAh = (batteryData?["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["FullChargeCapacity"] as? NSNumber)?.doubleValue
                        ?? (batteryData?["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                        ?? (dict["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue
                        ?? 0
                    designCapacityMAh = (batteryData?["DesignCapacity"] as? NSNumber)?.doubleValue
                        ?? (dict["DesignCapacity"] as? NSNumber)?.doubleValue
                        ?? 0
                }
            }
        }

        let hardwareChargeLimitPercent: Int? = isPresent
            ? HardwareSMCReader.readChargeLimitPercent()
            : nil

        return VitalsBatteryReading(
            level: level,
            isCharging: isCharging,
            source: sourceName,
            healthPercent: healthPercent,
            cycleCount: cycleCount,
            temperatureCelsius: temperatureCelsius,
            isPresent: isPresent,
            voltageVolts: voltageVolts,
            chargeWatts: chargeWatts,
            timeRemainingMinutes: timeRemainingMinutes,
            condition: condition,
            systemWatts: systemWatts,
            systemVolts: systemVolts,
            systemAmps: systemAmps,
            adapterWatts: adapterWatts,
            maxCapacityMAh: maxCapacityMAh,
            designCapacityMAh: designCapacityMAh,
            hardwareChargeLimitPercent: hardwareChargeLimitPercent
        )
    }

    func readMemoryBreakdown() -> VitalsMemoryReading {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(self.hostPort, HOST_VM_INFO64, $0, &count)
            }
        }

        let totalMem = Double(ProcessInfo.processInfo.physicalMemory)
        let totalGB = totalMem / 1_073_741_824.0

        guard result == KERN_SUCCESS else {
            return VitalsMemoryReading(
                usage: 0.45,
                usedGB: totalGB * 0.45,
                totalGB: totalGB,
                appGB: 4.0,
                wiredGB: 2.0,
                compressedGB: 1.0,
                swapUsedMB: 0.0,
                pressureLevel: "Normal",
                activeGB: 0,
                cachedGB: 0,
                freeGB: 0,
                swapTotalMB: 0
            )
        }

        let pageSize = Double(getpagesize())
        let active = Double(vmStats.active_count) * pageSize
        let wired = Double(vmStats.wire_count) * pageSize
        let compressed = Double(vmStats.compressor_page_count) * pageSize
        let used = active + wired + compressed
        let usedGB = used / 1_073_741_824.0
        let usage = min(max(used / totalMem, 0.0), 1.0)

        let wiredGB = (Double(vmStats.wire_count) * pageSize) / 1_073_741_824.0
        let compressedGB = (Double(vmStats.compressor_page_count) * pageSize) / 1_073_741_824.0
        let internalMinusPurgeable = (Double(max(Int64(vmStats.internal_page_count) - Int64(vmStats.purgeable_count), 0)) * pageSize) / 1_073_741_824.0
        let activeGB = (Double(vmStats.active_count) * pageSize) / 1_073_741_824.0
        let cachedGB = ((Double(vmStats.inactive_count) + Double(vmStats.speculative_count)) * pageSize) / 1_073_741_824.0
        let freeGB = max(totalGB - (usedGB + cachedGB), 0)
        let appGB = max(internalMinusPurgeable, activeGB)

        var swapUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapUsedMB: Double = 0.0
        var swapTotalMB: Double = 0.0
        if sysctlbyname("vm.swapusage", &swapUsage, &swapSize, nil, 0) == 0 {
            swapUsedMB = Double(swapUsage.xsu_used) / 1_048_576.0
            swapTotalMB = Double(swapUsage.xsu_total) / 1_048_576.0
        }

        let pressureLevel: String = {
            if usage >= 0.85 { return "Critical" }
            if usage >= 0.70 { return "Warning" }
            return "Normal"
        }()

        return VitalsMemoryReading(
            usage: usage,
            usedGB: usedGB,
            totalGB: totalGB,
            appGB: appGB,
            wiredGB: wiredGB,
            compressedGB: compressedGB,
            swapUsedMB: swapUsedMB,
            pressureLevel: pressureLevel,
            activeGB: activeGB,
            cachedGB: cachedGB,
            freeGB: freeGB,
            swapTotalMB: swapTotalMB
        )
    }

    func readCPUBreakdown() -> VitalsCPUBreakdownReading {
        var numProcessors: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0

        let result = host_processor_info(
            self.hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &numProcessors,
            &cpuInfo,
            &numCpuInfo
        )

        guard result == KERN_SUCCESS, let cpuInfo = cpuInfo else {
            return VitalsCPUBreakdownReading(
                totalUsage: 0.15,
                userUsage: 0.10,
                sysUsage: 0.05,
                idleUsage: 0.85,
                coreUsages: []
            )
        }

        var totalUsage: Double = 0.15
        var userUsage: Double = 0.10
        var sysUsage: Double = 0.05
        var idleUsage: Double = 0.85
        var coreUsages: [Double] = []

        lock.lock()
        let prev = previousCpuInfo
        let prevCount = previousCpuInfoCount

        if let prev, prevCount == numCpuInfo {
            var userTicks: Int64 = 0
            var sysTicks: Int64 = 0
            var idleTicks: Int64 = 0
            var totalTicks: Int64 = 0
            coreUsages.reserveCapacity(Int(numProcessors))

            for i in 0..<Int(numProcessors) {
                let userIdx = Int(CPU_STATE_MAX) * i + Int(CPU_STATE_USER)
                let sysIdx = Int(CPU_STATE_MAX) * i + Int(CPU_STATE_SYSTEM)
                let niceIdx = Int(CPU_STATE_MAX) * i + Int(CPU_STATE_NICE)
                let idleIdx = Int(CPU_STATE_MAX) * i + Int(CPU_STATE_IDLE)

                let u = max(Int64(cpuInfo[userIdx]) - Int64(prev[userIdx]), 0)
                let s = max(Int64(cpuInfo[sysIdx]) - Int64(prev[sysIdx]), 0)
                let n = max(Int64(cpuInfo[niceIdx]) - Int64(prev[niceIdx]), 0)
                let id = max(Int64(cpuInfo[idleIdx]) - Int64(prev[idleIdx]), 0)

                userTicks += (u + n)
                sysTicks += s
                idleTicks += id
                let coreTicks = u + s + n + id
                totalTicks += coreTicks
                coreUsages.append(
                    coreTicks > 0
                        ? Double(u + s + n) / Double(coreTicks)
                        : 0
                )
            }

            if totalTicks > 0 {
                let totalD = Double(totalTicks)
                totalUsage = Double(userTicks + sysTicks) / totalD
                userUsage = Double(userTicks) / totalD
                sysUsage = Double(sysTicks) / totalD
                idleUsage = Double(idleTicks) / totalD
            }
        }

        previousCpuInfo = cpuInfo
        previousCpuInfoCount = numCpuInfo
        lock.unlock()

        if let prev {
            let byteSize = vm_size_t(prevCount * mach_msg_type_number_t(MemoryLayout<integer_t>.stride))
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: prev), byteSize)
        }

        return VitalsCPUBreakdownReading(
            totalUsage: min(max(totalUsage, 0.0), 1.0),
            userUsage: min(max(userUsage, 0.0), 1.0),
            sysUsage: min(max(sysUsage, 0.0), 1.0),
            idleUsage: min(max(idleUsage, 0.0), 1.0),
            coreUsages: coreUsages.map { min(max($0, 0.0), 1.0) }
        )
    }

    func readGPUUsageDetailed() -> VitalsGPUReading {
        var iterator: io_iterator_t = 0
        let matchDict = IOServiceMatching("IOAccelerator")
        let result = IOServiceGetMatchingServices(kIOMainPortDefault, matchDict, &iterator)
        guard result == kIOReturnSuccess, iterator != 0 else {
            return VitalsGPUReading(device: 0, renderer: 0, tiler: 0, memoryInUseMB: 0, coreCount: 0)
        }
        defer { IOObjectRelease(iterator) }

        var device: Double = 0
        var renderer: Double = 0
        var tiler: Double = 0
        var memoryInUseMB: Double = 0
        var coreCount = 0
        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }

            var props: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
               let dict = props?.takeRetainedValue() as? [String: Any],
               let perfStats = dict["PerformanceStatistics"] as? [String: Any] {
                let devUtil = (perfStats["Device Utilization %"] as? NSNumber)?.doubleValue
                    ?? (perfStats["Device Utilization %"] as? Int).map(Double.init)
                let rendUtil = (perfStats["Renderer Utilization %"] as? NSNumber)?.doubleValue
                    ?? (perfStats["Renderer Utilization %"] as? Int).map(Double.init)
                let tilerUtil = (perfStats["Tiler Utilization %"] as? NSNumber)?.doubleValue
                    ?? (perfStats["Tiler Utilization %"] as? Int).map(Double.init)
                let memoryBytes = (perfStats["In use system memory"] as? NSNumber)?.doubleValue
                    ?? (perfStats["In use system memory"] as? Int).map(Double.init)

                if let devUtil {
                    device = max(device, devUtil / 100.0)
                } else if let rendUtil {
                    device = max(device, rendUtil / 100.0)
                }
                if let rendUtil { renderer = max(renderer, rendUtil / 100.0) }
                if let tilerUtil { tiler = max(tiler, tilerUtil / 100.0) }
                if let memoryBytes { memoryInUseMB = max(memoryInUseMB, memoryBytes / 1_048_576.0) }

                let cores = (dict["gpu-core-count"] as? NSNumber)?.intValue
                    ?? (dict["gpu-core-count"] as? Int)
                if let cores { coreCount = max(coreCount, cores) }
            }
        }
        return VitalsGPUReading(
            device: min(max(device, 0.0), 1.0),
            renderer: min(max(renderer, 0.0), 1.0),
            tiler: min(max(tiler, 0.0), 1.0),
            memoryInUseMB: max(memoryInUseMB, 0),
            coreCount: max(coreCount, 0)
        )
    }

    func readNetworkThroughputDetailed() -> VitalsNetworkReading {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else {
            return VitalsNetworkReading(
                down: 0.0,
                up: 0.0,
                totalReceivedGB: 0.0,
                totalSentGB: 0.0,
                interfaceName: "en0",
                localIP: "—",
                activeVPNInterface: nil
            )
        }
        defer { freeifaddrs(ifap) }

        var totalIn: UInt64 = 0
        var totalOut: UInt64 = 0
        var primaryInterface = "en0"
        var primaryIP = "—"
        var foundPrimary = false
        var activeVPNInterface: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = first

        while let cur = ptr {
            let flags = cur.pointee.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0
            let name = String(cString: cur.pointee.ifa_name)

            if isUp && !isLoopback {
                if let addr = cur.pointee.ifa_addr {
                    let family = addr.pointee.sa_family
                    if family == UInt8(AF_LINK), let data = cur.pointee.ifa_data {
                        let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                        totalIn += UInt64(ifData.ifi_ibytes)
                        totalOut += UInt64(ifData.ifi_obytes)
                    } else if family == UInt8(AF_INET) {
                        var addrBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                        var inAddr = sin.sin_addr
                        if inet_ntop(AF_INET, &inAddr, &addrBuf, socklen_t(INET_ADDRSTRLEN)) != nil {
                            let ipStr = addrBuf.withUnsafeBufferPointer { ptr -> String in
                                guard let base = ptr.baseAddress else { return "—" }
                                return String(validatingCString: base) ?? "—"
                            }
                            if !ipStr.hasPrefix("127.") && !foundPrimary {
                                primaryInterface = name
                                primaryIP = ipStr
                                if name == "en0" {
                                    foundPrimary = true
                                }
                            }
                            if activeVPNInterface == nil,
                               VitalsVPNDetector.isActiveVPNIPv4(interfaceName: name, isUp: isUp, isLoopback: isLoopback, ipAddress: ipStr) {
                                activeVPNInterface = name
                            }
                        }
                    } else if family == UInt8(AF_INET6), activeVPNInterface == nil {
                        let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                        let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }
                        if VitalsVPNDetector.isActiveVPNIPv6(interfaceName: name, isUp: isUp, isLoopback: isLoopback, addressBytes: bytes) {
                            activeVPNInterface = name
                        }
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }

        let totalReceivedGB = Double(totalIn) / 1_073_741_824.0
        let totalSentGB = Double(totalOut) / 1_073_741_824.0

        let now = Date()
        var downSpeed: Double = 0.0
        var upSpeed: Double = 0.0

        lock.lock()
        if let prevIn = previousNetworkInBytes,
           let prevOut = previousNetworkOutBytes,
           let prevTime = previousNetworkTimestamp {
            let elapsed = now.timeIntervalSince(prevTime)
            if elapsed > 0.05 {
                let deltaIn = Double(NetworkCounterDelta.bytes(previous: prevIn, current: totalIn))
                let deltaOut = Double(NetworkCounterDelta.bytes(previous: prevOut, current: totalOut))
                downSpeed = deltaIn / elapsed
                upSpeed = deltaOut / elapsed
            }
        }
        previousNetworkInBytes = totalIn
        previousNetworkOutBytes = totalOut
        previousNetworkTimestamp = now
        lock.unlock()

        return VitalsNetworkReading(
            down: max(downSpeed, 0.0),
            up: max(upSpeed, 0.0),
            totalReceivedGB: totalReceivedGB,
            totalSentGB: totalSentGB,
            interfaceName: primaryInterface,
            localIP: primaryIP,
            activeVPNInterface: activeVPNInterface
        )
    }
}

/// Dedicated background actor that runs all blocking IOKit, SMC, CoreWLAN,
/// Mach, disk, and network probes off `@MainActor` and returns an immutable
/// `HardwareVitalsProbeSnapshot` for a single fast state swap on the main actor.
public actor VitalsHardwareProbeWorker {
    private let kernelState: VitalsProbeKernelState
    private let onProbeExecution: (@Sendable () -> Void)?

    init(
        kernelState: VitalsProbeKernelState = VitalsProbeKernelState(),
        onProbeExecution: (@Sendable () -> Void)? = nil
    ) {
        self.kernelState = kernelState
        self.onProbeExecution = onProbeExecution
    }

    public func collectSnapshot(options: HardwareVitalsProbeOptions) -> HardwareVitalsProbeSnapshot {
        onProbeExecution?()
        return kernelState.collectSnapshot(options: options)
    }
}
