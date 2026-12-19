// Sources/PurahCore/Services/HardwareVitalsService.swift
import Foundation
import AppKit
import Darwin
import Observation
import IOKit
import IOKit.ps

public struct ProcessInfoItem: Identifiable, Sendable {
    public let id: Int32
    public var name: String
    public var cpuPercent: Double
    public var memoryPercent: Double
    public var memoryMB: Double
    public var networkDownBytesPerSecond: Double
    public var networkUpBytesPerSecond: Double
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    public var energyWatts: Double

    public init(
        id: Int32,
        name: String,
        cpuPercent: Double,
        memoryPercent: Double,
        memoryMB: Double = 0.0,
        networkDownBytesPerSecond: Double = 0.0,
        networkUpBytesPerSecond: Double = 0.0,
        diskReadBytesPerSecond: Double = 0.0,
        diskWriteBytesPerSecond: Double = 0.0,
        energyWatts: Double = 0.0
    ) {
        self.id = id
        self.name = name
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.memoryMB = memoryMB
        self.networkDownBytesPerSecond = networkDownBytesPerSecond
        self.networkUpBytesPerSecond = networkUpBytesPerSecond
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.energyWatts = energyWatts
    }
}

struct ProcessResourceCounters: Sendable, Equatable {
    let diskReadBytes: UInt64
    let diskWriteBytes: UInt64
    let energyNanojoules: UInt64

    func rates(since previous: ProcessResourceCounters?, elapsed: TimeInterval) -> ProcessResourceRates {
        guard let previous, elapsed > 0 else { return .zero }

        let readDelta = diskReadBytes >= previous.diskReadBytes
            ? diskReadBytes - previous.diskReadBytes
            : 0
        let writeDelta = diskWriteBytes >= previous.diskWriteBytes
            ? diskWriteBytes - previous.diskWriteBytes
            : 0
        let energyDelta = energyNanojoules >= previous.energyNanojoules
            ? energyNanojoules - previous.energyNanojoules
            : 0

        return ProcessResourceRates(
            diskReadBytesPerSecond: Double(readDelta) / elapsed,
            diskWriteBytesPerSecond: Double(writeDelta) / elapsed,
            energyWatts: Double(energyDelta) / elapsed / 1_000_000_000.0
        )
    }
}

struct ProcessResourceRates: Sendable, Equatable {
    let diskReadBytesPerSecond: Double
    let diskWriteBytesPerSecond: Double
    let energyWatts: Double

    static let zero = ProcessResourceRates(
        diskReadBytesPerSecond: 0,
        diskWriteBytesPerSecond: 0,
        energyWatts: 0
    )
}

/// Immutable process-sampling state. The expensive process walk runs off the
/// main actor, so it carries this snapshot in and returns a new one instead of
/// reading or mutating the service's observable state off-main.
private struct ProcessSamplingSnapshot: Sendable {
    let previousCPUTicks: [Int32: UInt64]
    let previousResources: [Int32: ProcessResourceCounters]
    let previousTimestamp: Date?
}

private struct ProcessNameCacheEntry: Sendable, Equatable {
    let executablePath: String
    let name: String
}

private struct ProcessSamplingInput: Sendable {
    let snapshot: ProcessSamplingSnapshot
    let nameCache: [Int32: ProcessNameCacheEntry]
    let bundleCache: [String: ProcessAppBundleInfo]
    let friendlyNames: [Int32: String]
    let networkSpeeds: [Int32: ProcessNetworkSpeed]
}

private struct ProcessSamplingOutput: Sendable {
    let items: [ProcessInfoItem]
    let cpuTicks: [Int32: UInt64]
    let resources: [Int32: ProcessResourceCounters]
    let timestamp: Date
    let nameCache: [Int32: ProcessNameCacheEntry]
    let bundleCache: [String: ProcessAppBundleInfo]
}

/// The process walk is intentionally outside the main-actor service. It reads
/// kernel state and immutable snapshots only, and returns a value for the main
/// actor to publish.
private enum ProcessSamplingWorker {
    static func sample(_ input: ProcessSamplingInput) -> ProcessSamplingOutput {
        let pids = allProcessIdentifiers()
        let processTable = processExecutableTable(for: pids)
        let appBundles = updateAppBundleCache(input.bundleCache, processTable: processTable)

        let now = Date()
        let previousCPUTimes = input.snapshot.previousCPUTicks
        let previousResources = input.snapshot.previousResources
        let previousTimestamp = input.snapshot.previousTimestamp
        // The first sample has no baseline: report 0% rather than a bogus
        // number, and use the current sample as the next baseline.
        let interval = previousTimestamp.map { now.timeIntervalSince($0) } ?? 0
        let hasBaseline = previousTimestamp != nil && interval > 0.05
        let totalMemBytes = Double(ProcessInfo.processInfo.physicalMemory)
        let coreCount = ProcessInfo.processInfo.activeProcessorCount

        var items: [ProcessInfoItem] = []
        items.reserveCapacity(pids.count)
        var sampledCPUTimes: [Int32: UInt64] = [:]
        var sampledResources: [Int32: ProcessResourceCounters] = [:]
        var names: [Int32: ProcessNameCacheEntry] = [:]
        names.reserveCapacity(pids.count)

        for (index, pid) in pids.enumerated() {
            // A cancelled walk must stop. The caller drops a cancelled answer,
            // so stopping early loses nothing — and a fast drawer close/open
            // no longer leaves the old 580-process sweep running beside the new.
            if index % 64 == 0, Task.isCancelled { break }
            let executablePath = processTable[pid]?.executablePath
            let name: String
            if let cached = input.nameCache[pid],
               cached.executablePath == (executablePath ?? "") {
                name = cached.name
            } else {
                let fallbackName = input.friendlyNames[pid] ?? processNameFromKernel(pid: pid)
                name = ProcessDisplayNameResolver.resolve(
                    pid: pid,
                    executablePath: executablePath,
                    fallbackName: fallbackName,
                    processTable: processTable,
                    appBundles: appBundles
                )
            }
            names[pid] = ProcessNameCacheEntry(
                executablePath: executablePath ?? "",
                name: name
            )

            var taskInfo = proc_taskinfo()
            let size = proc_pidinfo(
                pid,
                PROC_PIDTASKINFO,
                0,
                &taskInfo,
                Int32(MemoryLayout<proc_taskinfo>.size)
            )
            if size == MemoryLayout<proc_taskinfo>.size {
                let totalCPUTicks = taskInfo.pti_total_user + taskInfo.pti_total_system
                sampledCPUTimes[pid] = totalCPUTicks

                let cpuPercent = previousCPUTimes[pid].map {
                    ProcessCPUPercent.calculate(
                        previous: $0,
                        current: totalCPUTicks,
                        elapsed: interval,
                        coreCount: coreCount,
                        tickConversion: ProcessCPUPercent.machTickConversion
                    )
                } ?? 0
                let network = input.networkSpeeds[pid]
                var resources = ProcessResourceRates.zero

                var usage = rusage_info_v6()
                let usageResult = withUnsafeMutablePointer(to: &usage) { pointer in
                    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                        proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                    }
                }
                // Activity Monitor's Memory column is `phys_footprint`, not
                // RSS. Reporting resident size made Purah claim 156 MB while
                // the system said 46 MB for the same process.
                let memoryBytes = usageResult == 0
                    ? Double(usage.ri_phys_footprint)
                    : Double(taskInfo.pti_resident_size)
                let memPercent = min(max((memoryBytes / totalMemBytes) * 100.0, 0.0), 100.0)
                let memoryMB = memoryBytes / 1_048_576.0
                if usageResult == 0 {
                    let counters = ProcessResourceCounters(
                        diskReadBytes: usage.ri_diskio_bytesread,
                        diskWriteBytes: usage.ri_diskio_byteswritten,
                        energyNanojoules: usage.ri_energy_nj
                    )
                    if hasBaseline {
                        resources = counters.rates(
                            since: previousResources[pid],
                            elapsed: interval
                        )
                    }
                    sampledResources[pid] = counters
                }

                items.append(ProcessInfoItem(
                    id: pid,
                    name: name,
                    cpuPercent: cpuPercent,
                    memoryPercent: memPercent,
                    memoryMB: memoryMB,
                    networkDownBytesPerSecond: network?.downBytesPerSecond ?? 0,
                    networkUpBytesPerSecond: network?.upBytesPerSecond ?? 0,
                    diskReadBytesPerSecond: resources.diskReadBytesPerSecond,
                    diskWriteBytesPerSecond: resources.diskWriteBytesPerSecond,
                    energyWatts: resources.energyWatts
                ))
            }
        }

        items.sort { $0.memoryPercent > $1.memoryPercent }
        return ProcessSamplingOutput(
            items: items,
            cpuTicks: sampledCPUTimes,
            resources: sampledResources,
            timestamp: now,
            nameCache: names,
            bundleCache: appBundles
        )
    }

    private static func allProcessIdentifiers() -> [Int32] {
        let stride = MemoryLayout<pid_t>.stride
        let estimatedBytes = Int(proc_listpids(UInt32(PROC_ALL_PIDS), 0, nil, 0))
        var capacity = max(estimatedBytes, stride * 128)

        for _ in 0..<16 {
            var pids = [pid_t](repeating: 0, count: capacity / stride)
            let usedBytes = pids.withUnsafeMutableBytes { buffer in
                proc_listpids(
                    UInt32(PROC_ALL_PIDS),
                    0,
                    buffer.baseAddress,
                    Int32(buffer.count)
                )
            }
            guard usedBytes > 0 else { return [] }

            let usedCount = min(Int(usedBytes) / stride, pids.count)
            if Int(usedBytes) < capacity || usedCount < pids.count {
                return pids.prefix(usedCount).filter { $0 > 0 }
            }
            capacity *= 2
        }

        return []
    }

    private static func processExecutableTable(
        for pids: [Int32]
    ) -> [Int32: ProcessExecutableRecord] {
        var table: [Int32: ProcessExecutableRecord] = [:]
        table.reserveCapacity(pids.count)

        for (index, pid) in pids.enumerated() {
            if index % 64 == 0, Task.isCancelled { break }
            var info = proc_bsdinfo()
            let size = proc_pidinfo(
                pid,
                PROC_PIDTBSDINFO,
                0,
                &info,
                Int32(MemoryLayout<proc_bsdinfo>.size)
            )
            let parentPID = size > 0 ? Int32(clamping: info.pbi_ppid) : 0
            table[pid] = ProcessExecutableRecord(
                parentPID: parentPID,
                executablePath: processExecutablePath(pid: pid)
            )
        }
        return table
    }

    private static func processExecutablePath(pid: Int32) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard pathLength > 0 else { return nil }
        return cString(from: pathBuffer)
    }

    private static func processNameFromKernel(pid: Int32) -> String? {
        var nameBuffer = [CChar](repeating: 0, count: 256)
        let nameLength = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        guard nameLength > 0 else { return nil }
        return cString(from: nameBuffer)
    }

    private static func updateAppBundleCache(
        _ cache: [String: ProcessAppBundleInfo],
        processTable: [Int32: ProcessExecutableRecord]
    ) -> [String: ProcessAppBundleInfo] {
        var infos = cache
        for record in processTable.values {
            guard let path = record.executablePath,
                  let bundlePath = ProcessDisplayNameResolver.appBundlePath(in: path),
                  infos[bundlePath] == nil else {
                continue
            }
            infos[bundlePath] = appBundleInfo(at: bundlePath)
        }
        return infos
    }

    private static func appBundleInfo(at bundlePath: String) -> ProcessAppBundleInfo {
        let bundle = Bundle(url: URL(fileURLWithPath: bundlePath))
        let configuredName = ["CFBundleDisplayName", "CFBundleName"]
            .compactMap { bundle?.object(forInfoDictionaryKey: $0) as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let displayName = configuredName
            ?? ProcessDisplayNameResolver.lastPathComponent(
                of: (bundlePath as NSString).deletingPathExtension
            )
            ?? bundlePath
        let executableName = (bundle?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return ProcessAppBundleInfo(
            displayName: displayName,
            executableName: executableName?.isEmpty == true ? nil : executableName
        )
    }

    private static func cString(from buffer: [CChar]) -> String? {
        buffer.withUnsafeBufferPointer { pointer in
            guard let baseAddress = pointer.baseAddress else { return nil }
            return String(validatingCString: baseAddress)
        }
    }
}

public struct HardwareVitalsInfo: Sendable {
    public var cpuUsage: Double // 0.0 ~ 1.0
    public var gpuUsage: Double // 0.0 ~ 1.0
    public var memoryUsage: Double // 0.0 ~ 1.0
    public var memoryUsedGB: Double
    public var memoryTotalGB: Double
    public var diskFreeGB: Double
    public var diskTotalGB: Double
    public var batteryLevel: Int
    public var isCharging: Bool
    public var powerSource: String
    public var networkDownSpeed: Double // bytes/sec
    public var networkUpSpeed: Double // bytes/sec
    public var topProcesses: [ProcessInfoItem]

    // Deep Hardware Telemetry
    // CPU & System
    public var cpuUserUsage: Double
    public var cpuSystemUsage: Double
    public var cpuIdleUsage: Double
    public var cpuCoreUsages: [Double]
    public var loadAverage1m: Double
    public var loadAverage5m: Double
    public var loadAverage15m: Double
    public var chipModelName: String
    public var performanceCoreCount: Int
    public var efficiencyCoreCount: Int
    public var thermalStateLabel: String

    // Memory (RAM)
    public var memoryAppGB: Double
    public var memoryWiredGB: Double
    public var memoryCompressedGB: Double
    public var memorySwapUsedMB: Double
    public var memorySwapTotalMB: Double
    public var memoryActiveGB: Double
    public var memoryCachedGB: Double
    public var memoryFreeGB: Double
    public var memoryPressureLevel: String

    // Network
    public var networkInterfaceName: String
    public var localIPAddress: String
    public var networkTotalReceivedGB: Double
    public var networkTotalSentGB: Double
    public var activeVPNInterface: String?

    // Disk I/O
    public var diskReadBytesPerSec: Double
    public var diskWriteBytesPerSec: Double
    public var diskReadTotalGB: Double
    public var diskWriteTotalGB: Double
    public var gpuRendererUsage: Double
    public var gpuTilerUsage: Double
    public var gpuMemoryInUseMB: Double
    public var gpuCoreCount: Int

    // Battery & Thermal
    public var batteryHealthPercent: Int
    public var batteryCycleCount: Int
    public var batteryTemperatureCelsius: Double
    public var batteryIsPresent: Bool
    public var batteryVoltageVolts: Double
    public var batteryChargeWatts: Double
    public var batteryTimeRemainingMinutes: Int?
    public var batteryCondition: String
    public var powerSystemWatts: Double
    public var powerSystemVolts: Double
    public var powerSystemAmps: Double
    public var powerAdapterWatts: Double
    public var batteryMaxCapacityMAh: Double
    public var batteryDesignCapacityMAh: Double
    public var hardwareChargeLimitPercent: Int?

    // Thermal & cooling (best effort; `nil` when the hardware hides it).
    public var cpuTemperatureCelsius: Double?
    public var gpuTemperatureCelsius: Double?
    public var fanRPM: Int?
    public var fanCount: Int
    public var fanMinRPM: Int?
    public var fanMaxRPM: Int?

    // Wi-Fi link and reachability.
    public var wifiSSID: String
    public var wifiRSSI: Int
    public var wifiTransmitRateMbps: Double
    public var wifiChannel: Int
    public var wifiBand: String
    public var wifiLatencyMs: Double?
    public var wifiPacketLossPercent: Double?

    public var systemUptimeSeconds: Double

    public init(
        cpuUsage: Double = 0.15,
        gpuUsage: Double = 0.05,
        memoryUsage: Double = 0.45,
        memoryUsedGB: Double = 8.0,
        memoryTotalGB: Double = 16.0,
        diskFreeGB: Double = 256.0,
        diskTotalGB: Double = 512.0,
        batteryLevel: Int = 100,
        isCharging: Bool = false,
        powerSource: String = "AC Power",
        networkDownSpeed: Double = 0.0,
        networkUpSpeed: Double = 0.0,
        topProcesses: [ProcessInfoItem] = [],
        cpuUserUsage: Double = 0.10,
        cpuSystemUsage: Double = 0.05,
        cpuIdleUsage: Double = 0.85,
        cpuCoreUsages: [Double] = [],
        loadAverage1m: Double = 1.0,
        loadAverage5m: Double = 1.0,
        loadAverage15m: Double = 1.0,
        chipModelName: String = "Apple Silicon",
        performanceCoreCount: Int = 0,
        efficiencyCoreCount: Int = 0,
        thermalStateLabel: String = "Nominal",
        memoryAppGB: Double = 4.0,
        memoryWiredGB: Double = 2.0,
        memoryCompressedGB: Double = 1.0,
        memorySwapUsedMB: Double = 0.0,
        memorySwapTotalMB: Double = 0.0,
        memoryActiveGB: Double = 0.0,
        memoryCachedGB: Double = 0.0,
        memoryFreeGB: Double = 0.0,
        memoryPressureLevel: String = "Normal",
        networkInterfaceName: String = "en0",
        localIPAddress: String = "—",
        networkTotalReceivedGB: Double = 0.0,
        networkTotalSentGB: Double = 0.0,
        activeVPNInterface: String? = nil,
        diskReadBytesPerSec: Double = 0.0,
        diskWriteBytesPerSec: Double = 0.0,
        diskReadTotalGB: Double = 0.0,
        diskWriteTotalGB: Double = 0.0,
        gpuRendererUsage: Double = 0.0,
        gpuTilerUsage: Double = 0.0,
        gpuMemoryInUseMB: Double = 0.0,
        gpuCoreCount: Int = 0,
        batteryHealthPercent: Int = 100,
        batteryCycleCount: Int = 0,
        batteryTemperatureCelsius: Double = 31.0,
        batteryIsPresent: Bool = false,
        batteryVoltageVolts: Double = 0.0,
        batteryChargeWatts: Double = 0.0,
        batteryTimeRemainingMinutes: Int? = nil,
        batteryCondition: String = "Normal",
        powerSystemWatts: Double = 0.0,
        powerSystemVolts: Double = 0.0,
        powerSystemAmps: Double = 0.0,
        powerAdapterWatts: Double = 0.0,
        batteryMaxCapacityMAh: Double = 0.0,
        batteryDesignCapacityMAh: Double = 0.0,
        hardwareChargeLimitPercent: Int? = nil,
        cpuTemperatureCelsius: Double? = nil,
        gpuTemperatureCelsius: Double? = nil,
        fanRPM: Int? = nil,
        fanCount: Int = 0,
        fanMinRPM: Int? = nil,
        fanMaxRPM: Int? = nil,
        wifiSSID: String = "",
        wifiRSSI: Int = 0,
        wifiTransmitRateMbps: Double = 0.0,
        wifiChannel: Int = 0,
        wifiBand: String = "",
        wifiLatencyMs: Double? = nil,
        wifiPacketLossPercent: Double? = nil,
        systemUptimeSeconds: Double = 0.0
    ) {
        self.cpuUsage = cpuUsage
        self.gpuUsage = gpuUsage
        self.memoryUsage = memoryUsage
        self.memoryUsedGB = memoryUsedGB
        self.memoryTotalGB = memoryTotalGB
        self.diskFreeGB = diskFreeGB
        self.diskTotalGB = diskTotalGB
        self.batteryLevel = batteryLevel
        self.isCharging = isCharging
        self.powerSource = powerSource
        self.networkDownSpeed = networkDownSpeed
        self.networkUpSpeed = networkUpSpeed
        self.topProcesses = topProcesses
        self.cpuUserUsage = cpuUserUsage
        self.cpuSystemUsage = cpuSystemUsage
        self.cpuIdleUsage = cpuIdleUsage
        self.cpuCoreUsages = cpuCoreUsages
        self.loadAverage1m = loadAverage1m
        self.loadAverage5m = loadAverage5m
        self.loadAverage15m = loadAverage15m
        self.chipModelName = chipModelName
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.thermalStateLabel = thermalStateLabel
        self.memoryAppGB = memoryAppGB
        self.memoryWiredGB = memoryWiredGB
        self.memoryCompressedGB = memoryCompressedGB
        self.memorySwapUsedMB = memorySwapUsedMB
        self.memorySwapTotalMB = memorySwapTotalMB
        self.memoryActiveGB = memoryActiveGB
        self.memoryCachedGB = memoryCachedGB
        self.memoryFreeGB = memoryFreeGB
        self.memoryPressureLevel = memoryPressureLevel
        self.networkInterfaceName = networkInterfaceName
        self.localIPAddress = localIPAddress
        self.networkTotalReceivedGB = networkTotalReceivedGB
        self.networkTotalSentGB = networkTotalSentGB
        self.activeVPNInterface = activeVPNInterface
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.diskReadTotalGB = diskReadTotalGB
        self.diskWriteTotalGB = diskWriteTotalGB
        self.gpuRendererUsage = gpuRendererUsage
        self.gpuTilerUsage = gpuTilerUsage
        self.gpuMemoryInUseMB = gpuMemoryInUseMB
        self.gpuCoreCount = gpuCoreCount
        self.batteryHealthPercent = batteryHealthPercent
        self.batteryCycleCount = batteryCycleCount
        self.batteryTemperatureCelsius = batteryTemperatureCelsius
        self.batteryIsPresent = batteryIsPresent
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryChargeWatts = batteryChargeWatts
        self.batteryTimeRemainingMinutes = batteryTimeRemainingMinutes
        self.batteryCondition = batteryCondition
        self.powerSystemWatts = powerSystemWatts
        self.powerSystemVolts = powerSystemVolts
        self.powerSystemAmps = powerSystemAmps
        self.powerAdapterWatts = powerAdapterWatts
        self.batteryMaxCapacityMAh = batteryMaxCapacityMAh
        self.batteryDesignCapacityMAh = batteryDesignCapacityMAh
        self.hardwareChargeLimitPercent = hardwareChargeLimitPercent
        self.cpuTemperatureCelsius = cpuTemperatureCelsius
        self.gpuTemperatureCelsius = gpuTemperatureCelsius
        self.fanRPM = fanRPM
        self.fanCount = fanCount
        self.fanMinRPM = fanMinRPM
        self.fanMaxRPM = fanMaxRPM
        self.wifiSSID = wifiSSID
        self.wifiRSSI = wifiRSSI
        self.wifiTransmitRateMbps = wifiTransmitRateMbps
        self.wifiChannel = wifiChannel
        self.wifiBand = wifiBand
        self.wifiLatencyMs = wifiLatencyMs
        self.wifiPacketLossPercent = wifiPacketLossPercent
        self.systemUptimeSeconds = systemUptimeSeconds
    }
}

private final class CpuTelemetryBuffer: @unchecked Sendable {
    /// Per-PID CPU accounting. `pti_total_user + pti_total_system` is a
    /// monotonic mach-tick counter, so the delta is converted to nanoseconds
    /// before dividing by the wall-clock delta.
    var previousProcessCPUTicks: [Int32: UInt64] = [:]
    var previousProcessResources: [Int32: ProcessResourceCounters] = [:]
    var previousProcessSampleTimestamp: Date?
    /// A process keeps its name until its executable changes or its PID is
    /// reused; this turns the per-sample name walk into a path comparison.
    var processNames: [Int32: ProcessNameCacheEntry] = [:]
    /// Bundle display names are immutable for an app's lifetime, so read the
    /// Info.plist once per bundle rather than once per process sample.
    var appBundles: [String: ProcessAppBundleInfo] = [:]
}

/// `if_data` exposes 32-bit interface counters, so a busy interface can wrap
/// between two one-second samples. This assumes at most one wrap per interval.
enum NetworkCounterDelta {
    static let counterWidth: UInt64 = 1 << 32

    static func bytes(previous: UInt64, current: UInt64) -> UInt64 {
        if current >= previous {
            return current - previous
        }
        let previous32 = previous % counterWidth
        let current32 = current % counterWidth
        return (counterWidth - previous32 + current32) % counterWidth
    }
}

@Observable
@MainActor
public final class HardwareVitalsService {
    public static let shared = HardwareVitalsService()

    public private(set) var metrics: HardwareVitalsInfo = .init() {
        didSet {
            if Self.railSummaryChanged(from: railMetrics, to: metrics) {
                railMetrics = metrics
            }
        }
    }

    /// Quantized mirror of `metrics` observed by ambient rail bars so sub-2%
    /// idle telemetry jitter does not trigger 1 Hz SwiftUI rail diffs and
    /// CoreGraphics redraws when the Vitals drawer is closed.
    public private(set) var railMetrics: HardwareVitalsInfo = .init()

    private static func railSummaryChanged(from old: HardwareVitalsInfo, to new: HardwareVitalsInfo) -> Bool {
        if Int((old.cpuUsage * 50.0).rounded()) != Int((new.cpuUsage * 50.0).rounded()) { return true }
        if Int((old.gpuUsage * 50.0).rounded()) != Int((new.gpuUsage * 50.0).rounded()) { return true }
        if Int((old.memoryUsage * 50.0).rounded()) != Int((new.memoryUsage * 50.0).rounded()) { return true }
        if old.batteryLevel != new.batteryLevel || old.isCharging != new.isCharging || old.powerSource != new.powerSource { return true }
        let oldDiskPct = old.diskTotalGB > 0 ? Int((((old.diskTotalGB - old.diskFreeGB) / old.diskTotalGB) * 50.0).rounded()) : -1
        let newDiskPct = new.diskTotalGB > 0 ? Int((((new.diskTotalGB - new.diskFreeGB) / new.diskTotalGB) * 50.0).rounded()) : -1
        if oldDiskPct != newDiskPct { return true }
        let oldNetBucket = Int(((old.networkDownSpeed + old.networkUpSpeed) / 524_288.0).rounded())
        let newNetBucket = Int(((new.networkDownSpeed + new.networkUpSpeed) / 524_288.0).rounded())
        if oldNetBucket != newNetBucket { return true }
        if old.thermalStateLabel != new.thermalStateLabel { return true }
        return false
    }
    private var cpuBuffer = VitalsHistoryBuffer()
    private var gpuBuffer = VitalsHistoryBuffer()
    private var ramBuffer = VitalsHistoryBuffer()
    private var powerBuffer = VitalsHistoryBuffer()
    private var networkDownBuffer = VitalsHistoryBuffer()
    private var networkUpBuffer = VitalsHistoryBuffer()
    private var diskBuffer = VitalsHistoryBuffer()
    private var diskReadBuffer = VitalsHistoryBuffer()
    private var diskWriteBuffer = VitalsHistoryBuffer()
    private var wifiRSSIBuffer = VitalsHistoryBuffer()
    private var cpuTemperatureBuffer = VitalsHistoryBuffer()
    private var gpuTemperatureBuffer = VitalsHistoryBuffer()
    private var batteryStateHistory = VitalsStateHistory()

    @ObservationIgnored private var batteryStateBucketStart: Date?
    @ObservationIgnored private var batteryStateValue = 0

    public var cpuHistory: [VitalsHistoryPoint] { cpuBuffer.tiers.fast }
    public var gpuHistory: [VitalsHistoryPoint] { gpuBuffer.tiers.fast }
    public var ramHistory: [VitalsHistoryPoint] { ramBuffer.tiers.fast }
    public var powerHistory: [VitalsHistoryPoint] { powerBuffer.tiers.fast }
    public var networkDownHistory: [VitalsHistoryPoint] { networkDownBuffer.tiers.fast }
    public var networkUpHistory: [VitalsHistoryPoint] { networkUpBuffer.tiers.fast }
    public var diskHistory: [VitalsHistoryPoint] { diskBuffer.tiers.fast }
    public var diskReadHistory: [VitalsHistoryPoint] { diskReadBuffer.tiers.fast }
    public var diskWriteHistory: [VitalsHistoryPoint] { diskWriteBuffer.tiers.fast }
    public var wifiRSSIHistory: [VitalsHistoryPoint] { wifiRSSIBuffer.tiers.fast }
    public var cpuTemperatureHistory: [VitalsHistoryPoint] { cpuTemperatureBuffer.tiers.fast }
    public var gpuTemperatureHistory: [VitalsHistoryPoint] { gpuTemperatureBuffer.tiers.fast }
    public var batteryStatePoints: [VitalsHistoryPoint] { batteryStateHistory.points }

    public var selectedTimeScope: VitalsTimeScope = .realTime30s
    public private(set) var samplingInterval: TimeInterval = 1.0
    public var isDrawerVisible: Bool = false {
        didSet {
            guard isDrawerVisible != oldValue else { return }
            if isDrawerVisible {
                wifiService.start()
                if diskIOProbe != nil || batteryProbe != nil {
                    // Synchronous path preserved for injected test probes that
                    // inspect metrics immediately after flipping visibility.
                    refreshMetrics(includeProcesses: false)
                } else {
                    scheduleOffMainRefresh(includeProcesses: false, includeGPU: true)
                }
            } else {
                drawerRefreshTask?.cancel()
                drawerRefreshTask = nil
                wifiService.stop()
            }
        }
    }

    /// The rail's power gauge still needs the battery level while the drawer
    /// is closed. Other rail metrics do not, so the expensive IOKit battery
    /// probe follows the drawer or this explicit rail use.
    @ObservationIgnored public static var isPowerMetricVisibleOnRail = false

    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var drawerRefreshTask: Task<Void, Never>?
    @ObservationIgnored private let buffer = CpuTelemetryBuffer()
    @ObservationIgnored private let kernelState: VitalsProbeKernelState
    @ObservationIgnored private let probeWorker: VitalsHardwareProbeWorker
    @ObservationIgnored private let wifiService = VitalsWiFiService.shared
    @ObservationIgnored private var saveThrottleCounter = 0
    @ObservationIgnored private let processNetworkSampler: ProcessNetworkSampler
    @ObservationIgnored private var processNetworkTask: Task<Void, Never>?
    @ObservationIgnored private var processNetworkSpeeds: [Int32: ProcessNetworkSpeed] = [:]
    @ObservationIgnored private(set) var isProcessesTabVisible = false
    @ObservationIgnored private var processSamplingTask: Task<Void, Never>?
    @ObservationIgnored private var processSamplingGeneration = 0

    // Dedicated Permanent Storage: ~/Library/Application Support/Purah/Vitals/
    @ObservationIgnored public static let defaultStorageDirectory: URL = {
        // A test process mounts the pod, and unmounting saves history. Point
        // that at a throwaway directory so a test run can never overwrite the
        // person's real telemetry file.
        if PurahWorkspaceStore.isTestingEnvironment || NSClassFromString("XCTestCase") != nil {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent(
                    "PurahTests/Vitals-\(UUID().uuidString)",
                    isDirectory: true
                )
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Purah/Vitals", isDirectory: true)
    }()

    @ObservationIgnored public let storageDirectory: URL
    @ObservationIgnored private let diskIOProbe: (() -> (
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        readTotalGB: Double,
        writeTotalGB: Double
    ))?
    @ObservationIgnored private let batteryProbe: (() -> (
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
        designCapacityMAh: Double
    ))?
    @ObservationIgnored private var historyFileURL: URL {
        storageDirectory.appendingPathComponent("vitals_history.json")
    }

    public var isMonitoring: Bool {
        monitorTask != nil
    }

    private static let cachedChipModel: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        if size > 0 {
            var buffer = [CChar](repeating: 0, count: size)
            if sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 {
                if let str = buffer.withUnsafeBufferPointer({ ptr -> String? in
                    guard let base = ptr.baseAddress else { return nil }
                    return String(validatingCString: base)
                })?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                    return str
                }
            }
        }
        var modelSize = 0
        sysctlbyname("hw.model", nil, &modelSize, nil, 0)
        if modelSize > 0 {
            var modelBuffer = [CChar](repeating: 0, count: modelSize)
            if sysctlbyname("hw.model", &modelBuffer, &modelSize, nil, 0) == 0 {
                if let str = modelBuffer.withUnsafeBufferPointer({ ptr -> String? in
                    guard let base = ptr.baseAddress else { return nil }
                    return String(validatingCString: base)
                })?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
                    return str
                }
            }
        }
        return "Apple Silicon"
    }()

    private static let cachedCoreCounts: (p: Int, e: Int) = {
        var pCores: Int32 = 0
        var pSize = MemoryLayout<Int32>.size
        let pResult = sysctlbyname("hw.perflevel0.physicalcpu", &pCores, &pSize, nil, 0)

        var eCores: Int32 = 0
        var eSize = MemoryLayout<Int32>.size
        let eResult = sysctlbyname("hw.perflevel1.physicalcpu", &eCores, &eSize, nil, 0)

        let pCount = pResult == 0 ? Int(pCores) : 0
        let eCount = eResult == 0 ? Int(eCores) : 0
        if pCount == 0 && eCount == 0 {
            return (ProcessInfo.processInfo.activeProcessorCount, 0)
        }
        return (pCount, eCount)
    }()

    public init(
        storageDirectory: URL = defaultStorageDirectory,
        processNetworkSampler: ProcessNetworkSampler = ProcessNetworkSampler()
    ) {
        let state = VitalsProbeKernelState()
        self.kernelState = state
        self.probeWorker = VitalsHardwareProbeWorker(kernelState: state)
        self.storageDirectory = storageDirectory
        self.processNetworkSampler = processNetworkSampler
        self.diskIOProbe = nil
        self.batteryProbe = nil
        loadHistoryFromDisk()
        // Collect initial baseline snapshot on startup without kicking off continuous kernel polling
        refreshMetrics(includeProcesses: false)
    }

    init(
        storageDirectory: URL,
        processNetworkSampler: ProcessNetworkSampler = ProcessNetworkSampler(),
        onProbeExecution: (@Sendable () -> Void)? = nil
    ) {
        let state = VitalsProbeKernelState()
        self.kernelState = state
        self.probeWorker = VitalsHardwareProbeWorker(
            kernelState: state,
            onProbeExecution: onProbeExecution
        )
        self.storageDirectory = storageDirectory
        self.processNetworkSampler = processNetworkSampler
        self.diskIOProbe = nil
        self.batteryProbe = nil
        loadHistoryFromDisk()
        refreshMetrics(includeProcesses: false)
    }

    init(
        storageDirectory: URL,
        processNetworkSampler: ProcessNetworkSampler = ProcessNetworkSampler(),
        diskIOProbe: @escaping () -> (
            readBytesPerSec: Double,
            writeBytesPerSec: Double,
            readTotalGB: Double,
            writeTotalGB: Double
        ),
        batteryProbe: @escaping () -> (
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
            designCapacityMAh: Double
        )
    ) {
        let state = VitalsProbeKernelState()
        self.kernelState = state
        self.probeWorker = VitalsHardwareProbeWorker(kernelState: state)
        self.storageDirectory = storageDirectory
        self.processNetworkSampler = processNetworkSampler
        self.diskIOProbe = diskIOProbe
        self.batteryProbe = batteryProbe
        loadHistoryFromDisk()
        refreshMetrics(includeProcesses: false)
    }

    private func buffer(for metric: VitalsMetricType) -> VitalsHistoryBuffer {
        switch metric {
        case .cpu: return cpuBuffer
        case .gpu: return gpuBuffer
        case .ram: return ramBuffer
        case .power: return powerBuffer
        case .network: return networkDownBuffer
        case .disk: return diskBuffer
        }
    }

    private func applyFastCapacityToBuffers() {
        let capacity = VitalsHistoryBuffer.fastCapacity(forInterval: samplingInterval)
        cpuBuffer.setFastCapacity(capacity)
        gpuBuffer.setFastCapacity(capacity)
        ramBuffer.setFastCapacity(capacity)
        powerBuffer.setFastCapacity(capacity)
        networkDownBuffer.setFastCapacity(capacity)
        networkUpBuffer.setFastCapacity(capacity)
        diskBuffer.setFastCapacity(capacity)
        diskReadBuffer.setFastCapacity(capacity)
        diskWriteBuffer.setFastCapacity(capacity)
        wifiRSSIBuffer.setFastCapacity(capacity)
        cpuTemperatureBuffer.setFastCapacity(capacity)
        gpuTemperatureBuffer.setFastCapacity(capacity)
    }

    public func history(for metric: VitalsMetricType, scope: VitalsTimeScope? = nil) -> [VitalsHistoryPoint] {
        let activeScope = scope ?? selectedTimeScope
        let source = VitalsHistoryBuffer.source(
            tiers: buffer(for: metric).tiers,
            scope: activeScope,
            fastResolution: samplingInterval
        )
        let cutoff = Date().addingTimeInterval(-activeScope.durationSeconds)
        return source.points.filter { $0.timestamp >= cutoff }
    }

    public func networkUpHistory(scope: VitalsTimeScope? = nil) -> [VitalsHistoryPoint] {
        let activeScope = scope ?? selectedTimeScope
        let source = VitalsHistoryBuffer.source(
            tiers: networkUpBuffer.tiers,
            scope: activeScope,
            fastResolution: samplingInterval
        )
        let cutoff = Date().addingTimeInterval(-activeScope.durationSeconds)
        return source.points.filter { $0.timestamp >= cutoff }
    }

    public func diskReadHistory(scope: VitalsTimeScope? = nil) -> [VitalsHistoryPoint] {
        let activeScope = scope ?? selectedTimeScope
        let source = VitalsHistoryBuffer.source(
            tiers: diskReadBuffer.tiers,
            scope: activeScope,
            fastResolution: samplingInterval
        )
        let cutoff = Date().addingTimeInterval(-activeScope.durationSeconds)
        return source.points.filter { $0.timestamp >= cutoff }
    }

    public func diskWriteHistory(scope: VitalsTimeScope? = nil) -> [VitalsHistoryPoint] {
        let activeScope = scope ?? selectedTimeScope
        let source = VitalsHistoryBuffer.source(
            tiers: diskWriteBuffer.tiers,
            scope: activeScope,
            fastResolution: samplingInterval
        )
        let cutoff = Date().addingTimeInterval(-activeScope.durationSeconds)
        return source.points.filter { $0.timestamp >= cutoff }
    }

    // MARK: - Column API

    public func columns(
        for metric: VitalsMetricType,
        scope: VitalsTimeScope,
        maximumColumns: Int = 60
    ) -> [VitalsBucket] {
        VitalsHistoryBuffer.columns(
            tiers: buffer(for: metric).tiers,
            scope: scope,
            fastResolution: samplingInterval,
            maximumColumns: maximumColumns
        )
    }

    public func networkUpColumns(scope: VitalsTimeScope) -> [VitalsBucket] {
        VitalsHistoryBuffer.columns(
            tiers: networkUpBuffer.tiers,
            scope: scope,
            fastResolution: samplingInterval
        )
    }

    public func diskReadColumns(scope: VitalsTimeScope) -> [VitalsBucket] {
        VitalsHistoryBuffer.columns(
            tiers: diskReadBuffer.tiers,
            scope: scope,
            fastResolution: samplingInterval
        )
    }

    public func diskWriteColumns(scope: VitalsTimeScope) -> [VitalsBucket] {
        VitalsHistoryBuffer.columns(
            tiers: diskWriteBuffer.tiers,
            scope: scope,
            fastResolution: samplingInterval
        )
    }

    /// The real span the series can currently cover, used by the footers to
    /// say "12 h · available 1 h 20 m" while the tiers are still filling.
    public func availableSpan(for metric: VitalsMetricType, now: Date = Date()) -> TimeInterval {
        guard let oldest = buffer(for: metric).oldestTimestamp else { return 0 }
        return max(now.timeIntervalSince(oldest), 0)
    }

    public func batteryStateCells(range: TimeInterval, now: Date = Date()) -> [VitalsStateCell] {
        batteryStateHistory.cells(
            range: range,
            now: now,
            currentState: metrics.batteryIsPresent ? batteryStateValue : nil
        )
    }

    func recordBatteryState(_ state: Int, at now: Date) {
        let interval = VitalsStateHistory.interval
        let start = Date(
            timeIntervalSince1970: floor(now.timeIntervalSince1970 / interval) * interval
        )
        if let lastStart = batteryStateBucketStart {
            if start > lastStart {
                batteryStateHistory.appendCompleted(
                    start: lastStart,
                    state: batteryStateValue
                )
                batteryStateBucketStart = start
            }
        } else {
            batteryStateBucketStart = start
        }
        batteryStateValue = state
    }

    public func saveHistoryToDisk() {
        let pending = pendingBuckets()
        let container = VitalsPersistedHistory(
            cpu: cpuBuffer.tiers,
            gpu: gpuBuffer.tiers,
            ram: ramBuffer.tiers,
            power: powerBuffer.tiers,
            networkDown: networkDownBuffer.tiers,
            networkUp: networkUpBuffer.tiers,
            disk: diskBuffer.tiers,
            diskRead: diskReadBuffer.tiers,
            diskWrite: diskWriteBuffer.tiers,
            batteryState: batteryStateHistory,
            pendingMinute: pending.minute.isEmpty ? nil : pending.minute,
            pendingCoarse: pending.coarse.isEmpty ? nil : pending.coarse
        )
        do {
            try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            let data = try encoder.encode(container)
            try data.write(to: historyFileURL, options: .atomic)
        } catch {
            // Silently ignore disk write failures in background
        }
    }

    /// Every series' in-progress aggregation, keyed by its persisted name.
    private func pendingBuckets() -> (
        minute: [String: VitalsPendingBucket],
        coarse: [String: VitalsPendingBucket]
    ) {
        let series: [(String, VitalsHistoryBuffer)] = [
            ("cpu", cpuBuffer),
            ("gpu", gpuBuffer),
            ("ram", ramBuffer),
            ("power", powerBuffer),
            ("network", networkDownBuffer),
            ("networkUp", networkUpBuffer),
            ("disk", diskBuffer),
            ("diskRead", diskReadBuffer),
            ("diskWrite", diskWriteBuffer)
        ]
        var minute: [String: VitalsPendingBucket] = [:]
        var coarse: [String: VitalsPendingBucket] = [:]
        for (key, buffer) in series {
            minute[key] = buffer.pendingMinuteBucket
            coarse[key] = buffer.pendingCoarseBucket
        }
        return (minute.compactMapValues { $0 }, coarse.compactMapValues { $0 })
    }

    public func loadHistoryFromDisk() {
        guard FileManager.default.fileExists(atPath: historyFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: historyFileURL)
            let container = try JSONDecoder().decode(VitalsPersistedHistory.self, from: data)
            let now = Date()
            let fastCap = VitalsHistoryBuffer.fastCapacity(forInterval: samplingInterval)

            func filtered(_ history: VitalsTieredHistory) -> VitalsTieredHistory {
                VitalsTieredHistory(
                    fast: Array(history.fast
                        .filter { now.timeIntervalSince($0.timestamp) <= 300 }
                        .suffix(fastCap)),
                    minute: Array(history.minute
                        .filter { now.timeIntervalSince($0.timestamp) <= 3600 }
                        .suffix(VitalsHistoryBuffer.minuteCapacity)),
                    coarse: Array(history.coarse
                        .filter { now.timeIntervalSince($0.timestamp) <= 43_200 }
                        .suffix(VitalsHistoryBuffer.coarseCapacity))
                )
            }

            func restored(_ history: VitalsTieredHistory, key: String) -> VitalsHistoryBuffer {
                let pendingMinute = container.pendingMinute?[key].flatMap {
                    now.timeIntervalSince($0.start) <= 3_600 ? $0 : nil
                }
                let pendingCoarse = container.pendingCoarse?[key].flatMap {
                    now.timeIntervalSince($0.start) <= 43_200 ? $0 : nil
                }
                return VitalsHistoryBuffer(
                    tiers: filtered(history),
                    maximumFastSamples: fastCap,
                    pendingMinute: pendingMinute,
                    pendingCoarse: pendingCoarse
                )
            }

            self.cpuBuffer = restored(container.cpu, key: "cpu")
            self.gpuBuffer = restored(container.gpu, key: "gpu")
            self.ramBuffer = restored(container.ram, key: "ram")
            self.powerBuffer = restored(container.power, key: "power")
            self.networkDownBuffer = restored(container.networkDown, key: "network")
            self.networkUpBuffer = restored(container.networkUp, key: "networkUp")
            self.diskBuffer = restored(container.disk, key: "disk")
            self.diskReadBuffer = restored(container.diskRead, key: "diskRead")
            self.diskWriteBuffer = restored(container.diskWrite, key: "diskWrite")
            self.batteryStateHistory = VitalsStateHistory(
                points: container.batteryState.points.filter {
                    now.timeIntervalSince($0.timestamp) <= 43_200
                }
            )
        } catch {
            // In case of corrupt file, fallback to empty history
            cpuBuffer = VitalsHistoryBuffer()
            gpuBuffer = VitalsHistoryBuffer()
            ramBuffer = VitalsHistoryBuffer()
            powerBuffer = VitalsHistoryBuffer()
            networkDownBuffer = VitalsHistoryBuffer()
            networkUpBuffer = VitalsHistoryBuffer()
            diskBuffer = VitalsHistoryBuffer()
            diskReadBuffer = VitalsHistoryBuffer()
            diskWriteBuffer = VitalsHistoryBuffer()
            batteryStateHistory = VitalsStateHistory()
        }
    }

    private static func normalizedSamplingInterval(_ interval: TimeInterval) -> TimeInterval {
        guard interval.isFinite, interval >= 1 else { return 1 }
        return interval
    }

    public func startMonitoring(interval: TimeInterval = 1.0) {
        let interval = Self.normalizedSamplingInterval(interval)
        if monitorTask != nil {
            if abs(samplingInterval - interval) > 0.0001 {
                restartMonitoring(interval: interval)
            }
            return
        }
        samplingInterval = interval
        applyFastCapacityToBuffers()
        let saveIntervalTicks = Self.saveIntervalTicks(for: interval)
        monitorTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                guard let self = self else { break }
                self.saveThrottleCounter += 1
                // GPU is read from the whole IOAccelerator property dictionary and
                // is by far the most expensive probe here. It feeds a colour
                // signal, not a clock, so once every five ticks is plenty unless
                // someone is actually looking at the drawer.
                let includeProcesses = self.isProcessesTabVisible && (self.saveThrottleCounter % 3 == 0)
                let includeGPU = self.isDrawerVisible || self.saveThrottleCounter == 1 || self.saveThrottleCounter % 5 == 0
                let includeBattery = self.isDrawerVisible
                    || (Self.isPowerMetricVisibleOnRail && (self.saveThrottleCounter == 1 || self.saveThrottleCounter % 5 == 0))
                let includeDiskSpace = self.isDrawerVisible
                    || self.saveThrottleCounter == 1
                    || self.saveThrottleCounter % 10 == 0
                await self.refreshMetricsOffMain(
                    includeProcesses: includeProcesses,
                    includeGPU: includeGPU,
                    includeBatteryOverride: includeBattery,
                    includeDiskSpace: includeDiskSpace
                )
                guard !Task.isCancelled else { break }
                // The history is redrawn from memory; the file is a crash
                // recovery copy, and ten minutes of it is ~150MB a day instead
                // of ~1.4GB. `stopMonitoring` still writes on quit.
                if self.saveThrottleCounter >= saveIntervalTicks {
                    self.saveThrottleCounter = 0
                    self.saveHistoryToDisk()
                }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// The history file is a crash recovery copy, so its cadence is a wall
    /// clock budget, not a tick count: a slow sampler must not stretch the
    /// ten-minute save window to fifty.
    static func saveIntervalTicks(for interval: TimeInterval) -> Int {
        guard interval.isFinite, interval > 0 else { return 600 }
        return max(1, Int((600.0 / interval).rounded()))
    }

    /// Restarts an already-running monitor with a new cadence. If the monitor
    /// is idle, this only records the cadence so the next start uses it.
    public func restartMonitoring(interval: TimeInterval) {
        let interval = Self.normalizedSamplingInterval(interval)
        let wasMonitoring = monitorTask != nil
        guard wasMonitoring else {
            samplingInterval = interval
            applyFastCapacityToBuffers()
            return
        }
        guard abs(samplingInterval - interval) > 0.0001 else { return }
        // `stopMonitoring` is the real teardown and hides the Processes tab.
        // A cadence change is not a teardown, so restore the tab afterwards
        // or the inspector freezes with no way back on.
        let processesVisible = isProcessesTabVisible
        stopMonitoring()
        startMonitoring(interval: interval)
        if processesVisible {
            setProcessesTabVisible(true)
        }
    }

    public func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        drawerRefreshTask?.cancel()
        drawerRefreshTask = nil
        wifiService.stop()
        processSamplingTask?.cancel()
        processSamplingTask = nil
        processSamplingGeneration += 1
        setProcessesTabVisible(false)
        saveHistoryToDisk()
    }

    private func probeOptions(
        includeGPU: Bool,
        includeBatteryOverride: Bool? = nil,
        includeDiskSpace: Bool = true
    ) -> HardwareVitalsProbeOptions {
        HardwareVitalsProbeOptions(
            includeGPU: includeGPU,
            includeDrawerTelemetry: isDrawerVisible,
            includeBattery: includeBatteryOverride ?? (isDrawerVisible || Self.isPowerMetricVisibleOnRail),
            includeDiskSpace: includeDiskSpace,
            useLiveDiskIO: diskIOProbe == nil,
            useLiveBattery: batteryProbe == nil
        )
    }

    private func scheduleOffMainRefresh(includeProcesses: Bool, includeGPU: Bool) {
        drawerRefreshTask?.cancel()
        drawerRefreshTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.refreshMetricsOffMain(
                includeProcesses: includeProcesses,
                includeGPU: includeGPU
            )
        }
    }

    /// Runs all blocking IOKit, SMC, CoreWLAN, Mach, disk, and network probes
    /// on the dedicated non-main `VitalsHardwareProbeWorker` actor and swaps
    /// the resulting immutable snapshot onto `@MainActor` in one fast pass.
    public func refreshMetricsOffMain(
        includeProcesses: Bool = false,
        includeGPU: Bool = true,
        includeBatteryOverride: Bool? = nil,
        includeDiskSpace: Bool = true
    ) async {
        let options = probeOptions(
            includeGPU: includeGPU,
            includeBatteryOverride: includeBatteryOverride,
            includeDiskSpace: includeDiskSpace
        )
        let snapshot = await probeWorker.collectSnapshot(options: options)
        guard !Task.isCancelled else { return }
        applyProbeSnapshot(snapshot, includeProcesses: includeProcesses)
    }

    public func refreshMetrics(includeProcesses: Bool = true, includeGPU: Bool = true) {
        let options = probeOptions(includeGPU: includeGPU)
        let snapshot = kernelState.collectSnapshot(options: options)
        applyProbeSnapshot(snapshot, includeProcesses: includeProcesses)
    }

    private func applyProbeSnapshot(
        _ snapshot: HardwareVitalsProbeSnapshot,
        includeProcesses: Bool
    ) {
        let cpuBreakdown = snapshot.cpu
        let loads = snapshot.loads
        let gpuDetailed = snapshot.gpu
        let gpu = gpuDetailed?.device ?? metrics.gpuUsage
        let mem = snapshot.memory
        let disk: VitalsDiskSpaceReading = snapshot.diskSpace.totalGB > 0
            ? snapshot.diskSpace
            : VitalsDiskSpaceReading(freeGB: metrics.diskFreeGB, totalGB: metrics.diskTotalGB)
        let diskIO: VitalsDiskIOReading = {
            if let sampled = snapshot.diskIO {
                return sampled
            }
            if isDrawerVisible, let probe = diskIOProbe {
                let sampled = probe()
                return VitalsDiskIOReading(
                    readBytesPerSec: sampled.readBytesPerSec,
                    writeBytesPerSec: sampled.writeBytesPerSec,
                    readTotalGB: sampled.readTotalGB,
                    writeTotalGB: sampled.writeTotalGB
                )
            }
            return VitalsDiskIOReading(
                readBytesPerSec: metrics.diskReadBytesPerSec,
                writeBytesPerSec: metrics.diskWriteBytesPerSec,
                readTotalGB: metrics.diskReadTotalGB,
                writeTotalGB: metrics.diskWriteTotalGB
            )
        }()
        let battery: VitalsBatteryReading = {
            if let sampled = snapshot.battery {
                return sampled
            }
            if isDrawerVisible || Self.isPowerMetricVisibleOnRail, let probe = batteryProbe {
                let sampled = probe()
                return VitalsBatteryReading(
                    level: sampled.level,
                    isCharging: sampled.isCharging,
                    source: sampled.source,
                    healthPercent: sampled.healthPercent,
                    cycleCount: sampled.cycleCount,
                    temperatureCelsius: sampled.temperatureCelsius,
                    isPresent: sampled.isPresent,
                    voltageVolts: sampled.voltageVolts,
                    chargeWatts: sampled.chargeWatts,
                    timeRemainingMinutes: sampled.timeRemainingMinutes,
                    condition: sampled.condition,
                    systemWatts: sampled.systemWatts,
                    systemVolts: sampled.systemVolts,
                    systemAmps: sampled.systemAmps,
                    adapterWatts: sampled.adapterWatts,
                    maxCapacityMAh: sampled.maxCapacityMAh,
                    designCapacityMAh: sampled.designCapacityMAh,
                    hardwareChargeLimitPercent: nil
                )
            }
            return VitalsBatteryReading(
                level: metrics.batteryLevel,
                isCharging: metrics.isCharging,
                source: metrics.powerSource,
                healthPercent: metrics.batteryHealthPercent,
                cycleCount: metrics.batteryCycleCount,
                temperatureCelsius: metrics.batteryTemperatureCelsius,
                isPresent: metrics.batteryIsPresent,
                voltageVolts: metrics.batteryVoltageVolts,
                chargeWatts: metrics.batteryChargeWatts,
                timeRemainingMinutes: metrics.batteryTimeRemainingMinutes,
                condition: metrics.batteryCondition,
                systemWatts: metrics.powerSystemWatts,
                systemVolts: metrics.powerSystemVolts,
                systemAmps: metrics.powerSystemAmps,
                adapterWatts: metrics.powerAdapterWatts,
                maxCapacityMAh: metrics.batteryMaxCapacityMAh,
                designCapacityMAh: metrics.batteryDesignCapacityMAh,
                hardwareChargeLimitPercent: metrics.hardwareChargeLimitPercent
            )
        }()
        let net = snapshot.network
        let thermal = snapshot.thermalStateLabel
        let sensors = snapshot.sensors ?? VitalsThermalSensorReading(
            cpu: metrics.cpuTemperatureCelsius,
            gpu: metrics.gpuTemperatureCelsius,
            fanRPM: metrics.fanRPM,
            fanCount: metrics.fanCount,
            fanMinRPM: metrics.fanMinRPM,
            fanMaxRPM: metrics.fanMaxRPM
        )
        if let wifiLink = snapshot.wifiLink {
            wifiService.applyLinkReading(wifiLink)
        }

        metrics = HardwareVitalsInfo(
            cpuUsage: cpuBreakdown.totalUsage,
            gpuUsage: gpu,
            memoryUsage: mem.usage,
            memoryUsedGB: mem.usedGB,
            memoryTotalGB: mem.totalGB,
            diskFreeGB: disk.freeGB,
            diskTotalGB: disk.totalGB,
            batteryLevel: battery.level,
            isCharging: battery.isCharging,
            powerSource: battery.source,
            networkDownSpeed: net.down,
            networkUpSpeed: net.up,
            topProcesses: metrics.topProcesses,
            cpuUserUsage: cpuBreakdown.userUsage,
            cpuSystemUsage: cpuBreakdown.sysUsage,
            cpuIdleUsage: cpuBreakdown.idleUsage,
            cpuCoreUsages: cpuBreakdown.coreUsages,
            loadAverage1m: loads.load1m,
            loadAverage5m: loads.load5m,
            loadAverage15m: loads.load15m,
            chipModelName: Self.cachedChipModel,
            performanceCoreCount: Self.cachedCoreCounts.p,
            efficiencyCoreCount: Self.cachedCoreCounts.e,
            thermalStateLabel: thermal,
            memoryAppGB: mem.appGB,
            memoryWiredGB: mem.wiredGB,
            memoryCompressedGB: mem.compressedGB,
            memorySwapUsedMB: mem.swapUsedMB,
            memorySwapTotalMB: mem.swapTotalMB,
            memoryActiveGB: mem.activeGB,
            memoryCachedGB: mem.cachedGB,
            memoryFreeGB: mem.freeGB,
            memoryPressureLevel: mem.pressureLevel,
            networkInterfaceName: net.interfaceName,
            localIPAddress: net.localIP,
            networkTotalReceivedGB: net.totalReceivedGB,
            networkTotalSentGB: net.totalSentGB,
            activeVPNInterface: net.activeVPNInterface,
            diskReadBytesPerSec: diskIO.readBytesPerSec,
            diskWriteBytesPerSec: diskIO.writeBytesPerSec,
            diskReadTotalGB: max(diskIO.readTotalGB, metrics.diskReadTotalGB),
            diskWriteTotalGB: max(diskIO.writeTotalGB, metrics.diskWriteTotalGB),
            gpuRendererUsage: gpuDetailed?.renderer ?? metrics.gpuRendererUsage,
            gpuTilerUsage: gpuDetailed?.tiler ?? metrics.gpuTilerUsage,
            gpuMemoryInUseMB: gpuDetailed?.memoryInUseMB ?? metrics.gpuMemoryInUseMB,
            gpuCoreCount: gpuDetailed?.coreCount ?? metrics.gpuCoreCount,
            batteryHealthPercent: battery.healthPercent,
            batteryCycleCount: battery.cycleCount,
            batteryTemperatureCelsius: battery.temperatureCelsius,
            batteryIsPresent: battery.isPresent,
            batteryVoltageVolts: battery.voltageVolts,
            batteryChargeWatts: battery.chargeWatts,
            batteryTimeRemainingMinutes: battery.timeRemainingMinutes,
            batteryCondition: battery.condition,
            powerSystemWatts: battery.systemWatts,
            powerSystemVolts: battery.systemVolts,
            powerSystemAmps: battery.systemAmps,
            powerAdapterWatts: battery.adapterWatts,
            batteryMaxCapacityMAh: battery.maxCapacityMAh,
            batteryDesignCapacityMAh: battery.designCapacityMAh,
            hardwareChargeLimitPercent: battery.hardwareChargeLimitPercent,
            cpuTemperatureCelsius: sensors.cpu,
            gpuTemperatureCelsius: sensors.gpu,
            fanRPM: sensors.fanRPM,
            fanCount: sensors.fanCount,
            fanMinRPM: sensors.fanMinRPM,
            fanMaxRPM: sensors.fanMaxRPM,
            wifiSSID: wifiService.info.ssid,
            wifiRSSI: wifiService.info.rssi,
            wifiTransmitRateMbps: wifiService.info.transmitRateMbps,
            wifiChannel: wifiService.info.channel,
            wifiBand: wifiService.info.band,
            wifiLatencyMs: wifiService.info.latencyMs,
            wifiPacketLossPercent: wifiService.info.packetLossPercent,
            systemUptimeSeconds: snapshot.systemUptimeSeconds
        )

        let now = snapshot.sampledAt
        cpuBuffer.append(VitalsHistoryPoint(timestamp: now, value: cpuBreakdown.totalUsage))
        gpuBuffer.append(VitalsHistoryPoint(timestamp: now, value: gpu))
        ramBuffer.append(VitalsHistoryPoint(timestamp: now, value: mem.usage))
        powerBuffer.append(VitalsHistoryPoint(timestamp: now, value: Double(battery.level) / 100.0))
        // Throughput is stored raw, in bytes per second. The column bands map
        // it onto a log domain; the legacy dual-line graph normalises it at
        // its own call sites.
        networkDownBuffer.append(VitalsHistoryPoint(timestamp: now, value: net.down))
        networkUpBuffer.append(VitalsHistoryPoint(timestamp: now, value: net.up))
        let diskRatio = disk.totalGB > 0 ? (disk.totalGB - disk.freeGB) / disk.totalGB : 0.5
        diskBuffer.append(VitalsHistoryPoint(timestamp: now, value: diskRatio))
        diskReadBuffer.append(VitalsHistoryPoint(
            timestamp: now,
            value: diskIO.readBytesPerSec
        ))
        diskWriteBuffer.append(VitalsHistoryPoint(
            timestamp: now,
            value: diskIO.writeBytesPerSec
        ))
        // RSSI is only meaningful while the link is associated, and a closed
        // drawer would otherwise replay the last known value as a flat line.
        if isDrawerVisible, wifiService.info.rssi < 0 {
            wifiRSSIBuffer.append(VitalsHistoryPoint(
                timestamp: now,
                value: Double(wifiService.info.rssi)
            ))
        }
        if isDrawerVisible, let cpuTemperature = sensors.cpu, cpuTemperature > 0 {
            cpuTemperatureBuffer.append(VitalsHistoryPoint(
                timestamp: now,
                value: cpuTemperature
            ))
        }
        if isDrawerVisible, let gpuTemperature = sensors.gpu, gpuTemperature > 0 {
            gpuTemperatureBuffer.append(VitalsHistoryPoint(
                timestamp: now,
                value: gpuTemperature
            ))
        }
        let batteryState: Int = {
            guard battery.isPresent else { return 0 }
            if battery.level >= 100, !battery.isCharging, battery.source == "AC Power" {
                return 2
            }
            return battery.isCharging ? 1 : 0
        }()
        if battery.isPresent {
            recordBatteryState(batteryState, at: now)
        }

        // The rail only needs the cheap metrics above. The 580-process walk
        // runs in the background and publishes on a later main-actor turn.
        if includeProcesses {
            requestProcessRefresh()
        }
    }

    /// Like `refreshMetrics`, but runs all hardware probes off `@MainActor`
    /// and waits for the background process sample when requested so callers
    /// (tests, the Process Inspector opening) observe fresh data before returning.
    public func refreshMetricsAsync(includeProcesses: Bool = false) async {
        await refreshMetricsOffMain(includeProcesses: includeProcesses, includeGPU: true)
        if includeProcesses {
            // An explicit async refresh is a request for a fresh list even
            // when its caller has not yet toggled the inspector-visible flag.
            requestProcessRefresh(force: true)
            if let processSamplingTask {
                await processSamplingTask.value
            }
        }
    }

    /// `nettop` is visible-work only: the sampler runs while the Processes tab
    /// is on screen and stops as soon as it leaves the view hierarchy.
    public func setProcessesTabVisible(_ visible: Bool) {
        guard isProcessesTabVisible != visible else { return }
        isProcessesTabVisible = visible
        if visible {
            startProcessNetworkSampling()
            requestProcessRefresh(force: true)
        } else {
            processSamplingTask?.cancel()
            processSamplingTask = nil
            processSamplingGeneration += 1
            stopProcessNetworkSampling()
        }
    }

    public func killProcess(pid: Int32) {
        guard pid > 1 else { return }

        if let app = NSRunningApplication(processIdentifier: pid) {
            app.forceTerminate()
        } else {
            kill(pid, SIGTERM)
        }

        scheduleProcessRefreshAfterSignal()
    }

    public func terminateProcess(pid: Int32) {
        guard pid > 1 else { return }
        if let app = NSRunningApplication(processIdentifier: pid) {
            if !app.terminate() {
                _ = Darwin.kill(pid, SIGTERM)
            }
        } else {
            _ = Darwin.kill(pid, SIGTERM)
        }
        scheduleProcessRefreshAfterSignal()
    }

    public func forceKillProcess(pid: Int32) {
        guard pid > 1 else { return }
        _ = Darwin.kill(pid, SIGKILL)
        scheduleProcessRefreshAfterSignal()
    }

    public static func processExecutableURL(pid: Int32) -> URL? {
        guard pid > 0 else { return nil }
        if let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL {
            return bundleURL
        }
        var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        guard pathLength > 0 else { return nil }
        let path = pathBuffer.withUnsafeBufferPointer { pointer -> String? in
            guard let baseAddress = pointer.baseAddress else { return nil }
            return String(validatingCString: baseAddress)
        }
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func scheduleProcessRefreshAfterSignal() {
        Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.refreshMetricsOffMain(includeProcesses: true, includeGPU: false)
        }
    }

    /// Kick a background process sample. The drawer keeps rendering the last
    /// published list, so this can take as long as the process table needs.
    private func requestProcessRefresh(force: Bool = false) {
        guard force || isProcessesTabVisible else { return }
        guard processSamplingTask == nil else { return }

        let friendlyNames = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.compactMap { app -> (Int32, String)? in
                let pid = app.processIdentifier
                guard pid > 0,
                      let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty else { return nil }
                return (pid, name)
            }
        )
        let input = ProcessSamplingInput(
            snapshot: ProcessSamplingSnapshot(
                previousCPUTicks: buffer.previousProcessCPUTicks,
                previousResources: buffer.previousProcessResources,
                previousTimestamp: buffer.previousProcessSampleTimestamp
            ),
            nameCache: buffer.processNames,
            bundleCache: buffer.appBundles,
            friendlyNames: friendlyNames,
            networkSpeeds: processNetworkSpeeds
        )

        processSamplingGeneration += 1
        let generation = processSamplingGeneration
        processSamplingTask = Task { [weak self] in
            let output = await Self.sampleProcessesInBackground(input)
            guard !Task.isCancelled,
                  let self,
                  self.processSamplingGeneration == generation else { return }
            self.publishProcessSample(output)
        }
    }

    private nonisolated static func sampleProcessesInBackground(
        _ input: ProcessSamplingInput
    ) async -> ProcessSamplingOutput {
        // Cancel the detached walk with its waiter: cancelling the outer task
        // does not reach a `Task.detached` on its own, so the walk kept running
        // after the Processes tab closed.
        let walk = Task.detached(priority: .utility) {
            ProcessSamplingWorker.sample(input)
        }
        return await withTaskCancellationHandler {
            await walk.value
        } onCancel: {
            walk.cancel()
        }
    }

    private func publishProcessSample(_ output: ProcessSamplingOutput) {
        processSamplingTask = nil
        buffer.previousProcessCPUTicks = output.cpuTicks
        buffer.previousProcessResources = output.resources
        buffer.previousProcessSampleTimestamp = output.timestamp
        buffer.processNames = output.nameCache
        buffer.appBundles = output.bundleCache

        var updated = metrics
        updated.topProcesses = output.items
        metrics = updated
    }

    // MARK: - Mach Kernel & System APIs (delegated to VitalsProbeKernelState)

    public func readLoadAverages() -> (load1m: Double, load5m: Double, load15m: Double) {
        let reading = kernelState.readLoadAverages()
        return (reading.load1m, reading.load5m, reading.load15m)
    }

    public func readThermalStateLabel() -> String {
        kernelState.readThermalStateLabel()
    }

    public func readDiskIOThroughput() -> (
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        readTotalGB: Double,
        writeTotalGB: Double
    ) {
        let reading = kernelState.readDiskIOThroughput()
        return (reading.readBytesPerSec, reading.writeBytesPerSec, reading.readTotalGB, reading.writeTotalGB)
    }

    public func readBatteryInfo() -> (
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
        let r = kernelState.readBatteryInfo()
        return (
            r.level,
            r.isCharging,
            r.source,
            r.healthPercent,
            r.cycleCount,
            r.temperatureCelsius,
            r.isPresent,
            r.voltageVolts,
            r.chargeWatts,
            r.timeRemainingMinutes,
            r.condition,
            r.systemWatts,
            r.systemVolts,
            r.systemAmps,
            r.adapterWatts,
            r.maxCapacityMAh,
            r.designCapacityMAh,
            r.hardwareChargeLimitPercent
        )
    }

    public func readMemoryBreakdown() -> (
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
        let r = kernelState.readMemoryBreakdown()
        return (
            r.usage,
            r.usedGB,
            r.totalGB,
            r.appGB,
            r.wiredGB,
            r.compressedGB,
            r.swapUsedMB,
            r.pressureLevel,
            r.activeGB,
            r.cachedGB,
            r.freeGB,
            r.swapTotalMB
        )
    }

    public func readCPUBreakdown() -> (
        totalUsage: Double,
        userUsage: Double,
        sysUsage: Double,
        idleUsage: Double,
        coreUsages: [Double]
    ) {
        let r = kernelState.readCPUBreakdown()
        return (r.totalUsage, r.userUsage, r.sysUsage, r.idleUsage, r.coreUsages)
    }

    deinit {
        monitorTask?.cancel()
        drawerRefreshTask?.cancel()
        processNetworkTask?.cancel()
        processSamplingTask?.cancel()
    }

    private func startProcessNetworkSampling() {
        guard processNetworkTask == nil else { return }

        processNetworkSpeeds.removeAll()
        applyProcessNetworkSpeeds([:])

        processNetworkTask = Task { [weak self] in
            await self?.processNetworkSampler.reset()

            while !Task.isCancelled {
                guard let self else { break }
                let speeds = await self.processNetworkSampler.sample()
                guard !Task.isCancelled, self.isProcessesTabVisible else { break }
                self.applyProcessNetworkSpeeds(speeds)

                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    break
                }
            }
        }
    }

    private func stopProcessNetworkSampling() {
        isProcessesTabVisible = false
        processNetworkTask?.cancel()
        processNetworkTask = nil
    }

    private func applyProcessNetworkSpeeds(_ speeds: [Int32: ProcessNetworkSpeed]) {
        let appPIDs = Set(
            NSWorkspace.shared.runningApplications
                .map(\.processIdentifier)
                .filter { $0 > 0 }
        )
        let attributedSpeeds = attributeNetworkSpeeds(speeds, appPIDs: appPIDs)
        processNetworkSpeeds = attributedSpeeds.filter { appPIDs.contains($0.key) }
        guard !metrics.topProcesses.isEmpty else { return }

        var rows = metrics.topProcesses
        for index in rows.indices {
            let speed = processNetworkSpeeds[rows[index].id]
            rows[index].networkDownBytesPerSecond = speed?.downBytesPerSecond ?? 0
            rows[index].networkUpBytesPerSecond = speed?.upBytesPerSecond ?? 0
        }

        var updated = metrics
        updated.topProcesses = rows
        metrics = updated
    }

    private func attributeNetworkSpeeds(
        _ speeds: [Int32: ProcessNetworkSpeed],
        appPIDs: Set<Int32>
    ) -> [Int32: ProcessNetworkSpeed] {
        var parentPIDs: [Int32: Int32] = [:]
        for pid in speeds.keys {
            var info = proc_bsdinfo()
            let size = proc_pidinfo(
                pid,
                PROC_PIDTBSDINFO,
                0,
                &info,
                Int32(MemoryLayout<proc_bsdinfo>.size)
            )
            guard size > 0 else { continue }
            parentPIDs[pid] = Int32(clamping: info.pbi_ppid)
        }

        return ProcessNetworkAttribution.attribute(
            speeds,
            parentPIDs: parentPIDs,
            appPIDs: appPIDs
        )
    }

    // MARK: - Zero-Overhead GPU & Network Telemetry

    public func readGPUUsageDetailed() -> (
        device: Double,
        renderer: Double,
        tiler: Double,
        memoryInUseMB: Double,
        coreCount: Int
    ) {
        let r = kernelState.readGPUUsageDetailed()
        return (r.device, r.renderer, r.tiler, r.memoryInUseMB, r.coreCount)
    }

    public func readNetworkThroughputDetailed() -> (
        down: Double,
        up: Double,
        totalReceivedGB: Double,
        totalSentGB: Double,
        interfaceName: String,
        localIP: String,
        activeVPNInterface: String?
    ) {
        let r = kernelState.readNetworkThroughputDetailed()
        return (r.down, r.up, r.totalReceivedGB, r.totalSentGB, r.interfaceName, r.localIP, r.activeVPNInterface)
    }

}

/// Pure VPN tunnel address classifier.
///
/// macOS creates idle `utun0..3` interfaces with link-local `fe80::` IPv6
/// addresses even when no VPN is connected. Requiring a non-link-local IPv4
/// or global (non-`0xfe`, non-multicast, non-loopback/unspecified) IPv6
/// address eliminates those false positives.
public enum VitalsVPNDetector: Sendable {
    public static func isVPNInterfaceName(_ name: String) -> Bool {
        name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("ppp")
    }

    public static func isRoutableIPv4(_ ipAddress: String) -> Bool {
        guard !ipAddress.isEmpty,
              ipAddress != "0.0.0.0",
              !ipAddress.hasPrefix("127."),
              !ipAddress.hasPrefix("169.254.") else {
            return false
        }
        return true
    }

    public static func isGlobalIPv6(addressBytes: [UInt8]) -> Bool {
        guard addressBytes.count == 16 else { return false }
        let firstByte = addressBytes[0]
        guard firstByte != 0xfe, firstByte != 0xff else { return false }
        let isZeroPrefix = addressBytes[0..<15].allSatisfy { $0 == 0 }
        if isZeroPrefix && (addressBytes[15] == 0 || addressBytes[15] == 1) {
            return false
        }
        return true
    }

    public static func isActiveVPNIPv4(
        interfaceName: String,
        isUp: Bool,
        isLoopback: Bool,
        ipAddress: String
    ) -> Bool {
        guard isUp, !isLoopback, isVPNInterfaceName(interfaceName) else { return false }
        return isRoutableIPv4(ipAddress)
    }

    public static func isActiveVPNIPv6(
        interfaceName: String,
        isUp: Bool,
        isLoopback: Bool,
        addressBytes: [UInt8]
    ) -> Bool {
        guard isUp, !isLoopback, isVPNInterfaceName(interfaceName) else { return false }
        return isGlobalIPv6(addressBytes: addressBytes)
    }
}
