// Sources/PurahCore/Diagnostics/DiagnosticLogger.swift
import Foundation
import os

public enum DiagnosticLogLevel: String, Codable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

public struct DiagnosticLogEntry: Identifiable, Sendable, Codable {
    public let id: UUID
    public let timestamp: Date
    public let level: DiagnosticLogLevel
    public let category: String
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: DiagnosticLogLevel,
        category: String,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }

    private static let timeFormatStyle = Date.ISO8601FormatStyle(timeZone: .gmt)
        .time(includingFractionalSeconds: false)
        .timeSeparator(.colon)

    public var formattedLine: String {
        let timeStr = timestamp.formatted(Self.timeFormatStyle)
        return "[\(timeStr)] [\(level.rawValue)] [\(category)] \(message)"
    }
}

public final class DiagnosticLogger: Sendable {
    public static let shared = DiagnosticLogger()

    private let storage: OSAllocatedUnfairLock<[DiagnosticLogEntry]>
    private let stats: OSAllocatedUnfairLock<(stalls: Int, maxStallMs: Double)>
    /// The watchdog wakes the main actor once a second, so it is not started at
    /// launch: only the diagnostics surface needs stall numbers, and the handle
    /// now exists to stop it.
    private let watchdogTask = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    private let maxEntries = 1000

    public var isWatchdogRunning: Bool {
        watchdogTask.withLock { $0 != nil }
    }

    public var mainThreadStallsCount: Int {
        stats.withLock { $0.stalls }
    }

    private init() {
        self.storage = OSAllocatedUnfairLock(initialState: [])
        self.stats = OSAllocatedUnfairLock(initialState: (stalls: 0, maxStallMs: 0.0))
        log(level: .info, category: "Kernel", message: "DiagnosticLogger initialized")
    }

    public func log(level: DiagnosticLogLevel, category: String, message: String) {
        let entry = DiagnosticLogEntry(level: level, category: category, message: message)
        storage.withLock { entries in
            entries.append(entry)
            if entries.count > maxEntries {
                entries.removeFirst(entries.count - maxEntries)
            }
        }
    }

    public func debug(_ category: String, _ message: String) {
        log(level: .debug, category: category, message: message)
    }

    public func info(_ category: String, _ message: String) {
        log(level: .info, category: category, message: message)
    }

    public func warn(_ category: String, _ message: String) {
        log(level: .warning, category: category, message: message)
    }

    public func error(_ category: String, _ message: String) {
        log(level: .error, category: category, message: message)
    }

    public func recentEntries(limit: Int = 100) -> [DiagnosticLogEntry] {
        storage.withLock { entries in
            let count = min(entries.count, limit)
            return Array(entries.suffix(count))
        }
    }

    public func clear() {
        storage.withLock { entries in
            entries.removeAll()
        }
    }

    // MARK: - Main Thread Watchdog
    public func startWatchdog() {
        watchdogTask.withLock { handle in
            guard handle == nil else { return }
            handle = Task.detached(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    let start = Date()
                    let didRespond = await withTaskCancellationHandler {
                        await withCheckedContinuation { continuation in
                            Task { @MainActor in
                                continuation.resume(returning: true)
                            }
                        }
                    } onCancel: {}

                    let elapsedMs = Date().timeIntervalSince(start) * 1000.0
                    if didRespond && elapsedMs > 1200.0 {
                        self?.recordStall(durationMs: elapsedMs)
                    }
                }
            }
        }
    }

    /// Stops the once-a-second main-actor wake. Idempotent.
    public func stopWatchdog() {
        watchdogTask.withLock { handle in
            handle?.cancel()
            handle = nil
        }
    }

    private func recordStall(durationMs: Double) {
        stats.withLock { current in
            current.stalls += 1
            current.maxStallMs = max(current.maxStallMs, durationMs)
        }

        warn("Watchdog", "MainActor unresponsive stall detected: \(Int(durationMs))ms")
    }

    // MARK: - Diagnostic Report Generation
    @MainActor
    public func generateReport(
        store: PurahWorkspaceStore? = nil,
        runway: ScriptRunwayService? = nil
    ) -> String {
        let isPurahBundle = Bundle.main.bundleIdentifier?.lowercased().contains("purah") == true
        let appVersion = (isPurahBundle
            ? Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            : nil) ?? PurahCore.version
        let appBuild = (isPurahBundle
            ? Bundle.main.infoDictionary?["CFBundleVersion"] as? String
            : nil) ?? "dev"

        var report = "=== PROJECT PURAH DIAGNOSTIC REPORT ===\n"
        report += "App Version: Purah v\(appVersion) (build \(appBuild))\n"
        report += "Generated: \(Date().description(with: .current))\n\n"

        // 1. Host System
        report += "-- [HOST SYSTEM] --\n"
        report += "OS Version: \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        report += "Physical Memory: \(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024)) GB\n"
        report += "Processors: \(ProcessInfo.processInfo.processorCount) cores (active: \(ProcessInfo.processInfo.activeProcessorCount))\n\n"

        // 2. MainActor Watchdog
        // Do not start the 1Hz watchdog here: report generation can be called
        // from tests or one-off exports when DiagnosticReportView is not open,
        // and starting it here would leave a 1Hz main-actor timer running forever.
        let (stalls, maxStall) = stats.withLock { ($0.stalls, $0.maxStallMs) }
        let watchdogActive = isWatchdogRunning
        let watchdogStatus: String = {
            if stalls > 0 { return "Stalls Encountered" }
            return watchdogActive ? "Healthy (Active, No Stalls)" : "Idle (No Stalls Recorded)"
        }()
        report += "-- [MAIN THREAD HEALTH] --\n"
        report += "Total MainActor Stalls: \(stalls)\n"
        report += "Max Stall Duration: \(String(format: "%.1f", maxStall))ms\n"
        report += "Watchdog Status: \(watchdogStatus)\n\n"

        // 3. Telemetry Snapshot
        let vitals = HardwareVitalsService.shared.metrics
        report += "-- [HARDWARE TELEMETRY SNAPSHOT] --\n"
        report += "CPU: \(Int(vitals.cpuUsage * 100))%\n"
        report += "GPU: \(Int(vitals.gpuUsage * 100))%\n"
        report += "RAM: \(String(format: "%.1f", vitals.memoryUsedGB)) / \(String(format: "%.1f", vitals.memoryTotalGB)) GB (\(Int(vitals.memoryUsage * 100))%)\n"
        report += "Power: \(vitals.batteryLevel)% (\(vitals.isCharging ? "Charging" : "Battery"), \(vitals.powerSource))\n"
        report += "Disk: \(String(format: "%.1f", vitals.diskFreeGB)) GB Free / \(String(format: "%.1f", vitals.diskTotalGB)) GB Total\n"
        report += "Network: ↓ \(String(format: "%.1f", vitals.networkDownSpeed / 1024)) KB/s · ↑ \(String(format: "%.1f", vitals.networkUpSpeed / 1024)) KB/s\n\n"

        // 4. Scripts Runway
        //
        // Names and shapes only. This report is meant to be pasted into an
        // issue, and both a script and its stdout can hold secrets or tokens
        // (`curl -H "Authorization: Bearer …"`); quoting either turns a bug
        // report into a leak.
        let activeRunway = runway ?? ScriptRunwayService.shared
        report += "-- [SCRIPT RUNWAY ACTIONS] --\n"
        report += "Action Count: \(activeRunway.actions.count)\n"
        for (idx, a) in activeRunway.actions.enumerated() {
            let lineCount = a.scriptContent.components(separatedBy: .newlines).count
            report += "[\(idx + 1)] \(a.name) (\(a.commandType.rawValue.uppercased())), \(lineCount) line(s), body withheld\n"
        }
        if let lastOutput = activeRunway.lastOutput {
            let lineCount = lastOutput.isEmpty ? 0 : lastOutput.components(separatedBy: .newlines).count
            report += "Last Output: \(lastOutput.count) char(s), \(lineCount) line(s), output withheld\n"
        }
        report += "\n"

        // 5. Recent Diagnostic Logs
        let recent = recentEntries(limit: 200)
        report += "-- [RECENT EVENT LOGS (\(recent.count) entries)] --\n"
        for entry in recent {
            report += "\(entry.formattedLine)\n"
        }

        // 6. Previous Crashes
        //
        // A report generated *after* a crash should say the app crashed, not
        // start from a clean slate — otherwise pressing "copy report" right
        // after the rails reappear looks like nothing ever went wrong.
        report += "\n-- [RECORDED CRASHES] --\n"
        if let crashes = CrashReporter.readLog() {
            report += crashes
            report += "(Saved at \(CrashReporter.logPath))\n"
        } else {
            report += "None recorded.\n"
        }

        report += "=== END OF REPORT ===\n"

        return report
    }
}
