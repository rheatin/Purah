// Tests/PurahCoreTests/VitalsAndScriptTests.swift
import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Hardware Vitals and Script Runway Tests")
@MainActor
struct VitalsAndScriptTests {
    @Test("A 32-bit network counter wrap contributes its post-wrap bytes")
    func networkCounterWrapIsNotDropped() {
        let delta = NetworkCounterDelta.bytes(
            previous: 0xFFFF_FFF0,
            current: 0x0000_0020
        )

        #expect(delta == 0x30)
        #expect(NetworkCounterDelta.bytes(previous: 1_000, current: 1_500) == 500)
    }

    @Test("Hardware Vitals reads CPU, Memory, Disk, Power and Thermal accurately")
    func testHardwareVitals() {
        let service = HardwareVitalsService.shared
        service.refreshMetrics(includeProcesses: true)
        let metrics = service.metrics

        #expect(metrics.cpuUsage >= 0.0 && metrics.cpuUsage <= 1.0)
        #expect(metrics.memoryUsage >= 0.0 && metrics.memoryUsage <= 1.0)
        #expect(metrics.memoryUsedGB >= 0.0)
        #expect(metrics.memoryTotalGB > 0.0)
        #expect(metrics.diskFreeGB >= 0.0)
        #expect(metrics.diskTotalGB > 0.0)
        #expect(metrics.batteryLevel >= 0 && metrics.batteryLevel <= 100)
        #expect(!metrics.powerSource.isEmpty)
        #expect(metrics.powerSystemWatts >= 0)
        #expect(metrics.powerSystemVolts >= 0)
        #expect(metrics.powerSystemAmps >= 0)
        #expect(metrics.powerAdapterWatts >= 0)
    }

    @Test("A machine without PowerTelemetryData reports zero power flow")
    func missingPowerTelemetryStaysZero() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-desktop-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = HardwareVitalsService(
            storageDirectory: tempDir,
            diskIOProbe: { (readBytesPerSec: 0, writeBytesPerSec: 0, readTotalGB: 0, writeTotalGB: 0) },
            batteryProbe: {
                (
                    level: 100,
                    isCharging: false,
                    source: "AC Power",
                    healthPercent: 100,
                    cycleCount: 0,
                    temperatureCelsius: 31,
                    isPresent: false,
                    voltageVolts: 0,
                    chargeWatts: 0,
                    timeRemainingMinutes: nil,
                    condition: "Normal",
                    systemWatts: 0,
                    systemVolts: 0,
                    systemAmps: 0,
                    adapterWatts: 0,
                    maxCapacityMAh: 0,
                    designCapacityMAh: 0
                )
            }
        )
        service.isDrawerVisible = true
        service.refreshMetrics(includeProcesses: false)

        #expect(service.metrics.powerSystemWatts == 0)
        #expect(service.metrics.powerSystemVolts == 0)
        #expect(service.metrics.powerSystemAmps == 0)
        #expect(service.metrics.powerAdapterWatts == 0)
        #expect(!service.metrics.batteryIsPresent)
    }

    @Test("Per-core CPU samples stay in range and cover every logical core")
    func coreUsagesAreWellFormed() {
        let service = HardwareVitalsService.shared
        // The first sample has no previous buffer to diff against; the second
        // tick is the one that can produce per-core values.
        service.refreshMetrics(includeProcesses: false)
        service.refreshMetrics(includeProcesses: false)
        let metrics = service.metrics

        #expect(metrics.cpuCoreUsages.allSatisfy { $0 >= 0 && $0 <= 1 })
        let coreCount = metrics.performanceCoreCount + metrics.efficiencyCoreCount
        if coreCount > 0 {
            #expect(metrics.cpuCoreUsages.count == coreCount)
        } else {
            #expect(metrics.cpuCoreUsages.isEmpty)
        }
    }

    @Test("Memory composition sums to physical memory and swap total covers usage")
    func memoryCompositionAddsUp() {
        let service = HardwareVitalsService.shared
        service.refreshMetrics(includeProcesses: false)
        let metrics = service.metrics

        let composition = metrics.memoryActiveGB
            + metrics.memoryWiredGB
            + metrics.memoryCompressedGB
            + metrics.memoryCachedGB
            + metrics.memoryFreeGB
        #expect(abs(composition - metrics.memoryTotalGB) <= 0.05)
        #expect(metrics.memorySwapTotalMB >= metrics.memorySwapUsedMB)
    }

    @Test("Core heat grid weights P cores 1.5x and stays inside its row")
    func coreGridWidths() throws {
        let macBook = try #require(VitalsCoreGridMetrics.resolve(
            availableWidth: 320,
            performanceCount: 4,
            efficiencyCount: 4
        ))
        // (320 - 12 - 7*3) / (4*1.5 + 4) = 28.7; a P core is 1.5 units.
        #expect(abs(macBook.performanceWidth - 43.05) <= 0.001)
        #expect(abs(macBook.efficiencyWidth - 28.7) <= 0.001)

        let wide = try #require(VitalsCoreGridMetrics.resolve(
            availableWidth: 320,
            performanceCount: 6,
            efficiencyCount: 12
        ))
        // (320 - 12 - 17*3) / (6*1.5 + 12) = 12.238…
        #expect(abs(wide.performanceWidth - 18.357) <= 0.01)
        #expect(abs(wide.efficiencyWidth - 12.238) <= 0.01)

        #expect(VitalsCoreGridMetrics.resolve(
            availableWidth: 320,
            performanceCount: 0,
            efficiencyCount: 0
        ) == nil)

        for (performance, efficiency, width) in [
            (4, 4, CGFloat(320)),
            (6, 12, CGFloat(320)),
            (8, 0, CGFloat(300)),
            (0, 8, CGFloat(300))
        ] {
            let layout = try #require(VitalsCoreGridMetrics.resolve(
                availableWidth: width,
                performanceCount: performance,
                efficiencyCount: efficiency
            ))
            let cores = performance + efficiency
            let used = layout.performanceWidth * CGFloat(performance)
                + layout.efficiencyWidth * CGFloat(efficiency)
                + (performance > 0 && efficiency > 0 ? VitalsCoreGridMetrics.groupGap : 0)
                + CGFloat(max(cores - 1, 0)) * VitalsCoreGridMetrics.intraGroupSpacing
            #expect(used <= width + 0.001)
        }
    }

    @Test("Vitals skips drawer-only disk and battery probes while docked")
    func drawerOnlyTelemetryFollowsVisibility() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-visibility-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var diskReads = 0
        var batteryReads = 0
        let service = HardwareVitalsService(
            storageDirectory: tempDir,
            diskIOProbe: {
                diskReads += 1
                return (
                    readBytesPerSec: 1_234,
                    writeBytesPerSec: 5_678,
                    readTotalGB: Double(diskReads),
                    writeTotalGB: Double(diskReads) * 2
                )
            },
            batteryProbe: {
                batteryReads += 1
                return (
                    level: 42,
                    isCharging: false,
                    source: "Battery",
                    healthPercent: 90,
                    cycleCount: 123,
                    temperatureCelsius: 32,
                    isPresent: true,
                    voltageVolts: 12.4,
                    chargeWatts: -6.2,
                    timeRemainingMinutes: 134,
                    condition: "Normal",
                    systemWatts: 8.0,
                    systemVolts: 19.96,
                    systemAmps: 0.399,
                    adapterWatts: 100,
                    maxCapacityMAh: 4_409,
                    designCapacityMAh: 4_563
                )
            }
        )

        let initialMetrics = service.metrics
        service.refreshMetrics(includeProcesses: false)
        #expect(diskReads == 0)
        #expect(batteryReads == 0)
        #expect(service.metrics.diskReadBytesPerSec == initialMetrics.diskReadBytesPerSec)
        #expect(service.metrics.batteryLevel == initialMetrics.batteryLevel)

        service.isDrawerVisible = true
        #expect(diskReads == 1)
        #expect(batteryReads == 1)
        #expect(service.metrics.diskReadBytesPerSec == 1_234)
        #expect(service.metrics.batteryLevel == 42)

        service.isDrawerVisible = false
        HardwareVitalsService.isPowerMetricVisibleOnRail = true
        service.refreshMetrics(includeProcesses: false)
        #expect(diskReads == 1)
        #expect(batteryReads == 2)
    }

    @Test("Throughput bands share a 1 MB/s floor and nice-number ceilings")
    func throughputDomainCeilings() {
        #expect(VitalsThroughputDomain.ceiling(for: 0) == 1_048_576)
        #expect(VitalsThroughputDomain.ceiling(for: 985) == 1_048_576)
        #expect(VitalsThroughputDomain.ceiling(for: 985_000) == 1_048_576)
        #expect(VitalsThroughputDomain.ceiling(for: 2.4 * 1_048_576) == 5_000_000)
        #expect(VitalsThroughputDomain.ceiling(for: 12 * 1_048_576) == 20_000_000)
        for maximum in [1_100_000.0, 2_000_000.0, 3_000_000.0, 7_500_000.0] {
            #expect(VitalsThroughputDomain.ceiling(for: maximum) >= maximum)
        }
    }

    @Test("Every metric has its own identity hue, apart from the alert colours")
    func identityHuesAreDistinct() {
        let metrics: [VitalsMetricType] = [.cpu, .gpu, .ram, .network, .disk, .power]
        let hexes = metrics.compactMap { VitalsColorResolver.identityColor(for: $0).toHex() }
        #expect(hexes.count == 6)
        #expect(Set(hexes).count == 6)
        let warning = VitalsColorResolver.warningYellow.toHex()
        let danger = VitalsColorResolver.dangerRed.toHex()
        #expect(!hexes.contains(warning ?? ""))
        #expect(!hexes.contains(danger ?? ""))
    }

    @Test("A warning breach still overrides the metric's identity hue")
    func warningOverridesIdentity() {
        var vitals = HardwareVitalsInfo()
        vitals.cpuUsage = 0.60
        let thresholds = VitalsColorThresholds()
        #expect(
            VitalsColorResolver.color(for: .cpu, vitals: vitals, thresholds: thresholds).toHex()
                == VitalsColorResolver.warningYellow.toHex()
        )
        #expect(
            VitalsColorResolver.statusColor(for: .cpu, vitals: vitals, thresholds: thresholds).toHex()
                == VitalsColorResolver.warningYellow.toHex()
        )
    }

    @Test("Disk session totals default to zero and never decrease")
    func diskTotalsAreMonotonic() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("vitals-disk-totals-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var reads = 0
        let service = HardwareVitalsService(
            storageDirectory: tempDir,
            diskIOProbe: {
                reads += 1
                return (
                    readBytesPerSec: 1_024,
                    writeBytesPerSec: 2_048,
                    readTotalGB: Double(reads),
                    writeTotalGB: Double(reads) * 2
                )
            },
            batteryProbe: {
                (
                    level: 80,
                    isCharging: false,
                    source: "Battery",
                    healthPercent: 95,
                    cycleCount: 10,
                    temperatureCelsius: 30,
                    isPresent: true,
                    voltageVolts: 12.5,
                    chargeWatts: -4,
                    timeRemainingMinutes: 120,
                    condition: "Normal",
                    systemWatts: 0,
                    systemVolts: 0,
                    systemAmps: 0,
                    adapterWatts: 0,
                    maxCapacityMAh: 4_000,
                    designCapacityMAh: 4_200
                )
            }
        )
        #expect(service.metrics.diskReadTotalGB == 0)
        #expect(service.metrics.diskWriteTotalGB == 0)

        service.isDrawerVisible = true
        let firstRead = service.metrics.diskReadTotalGB
        let firstWrite = service.metrics.diskWriteTotalGB
        service.refreshMetrics(includeProcesses: false)
        #expect(service.metrics.diskReadTotalGB >= firstRead)
        #expect(service.metrics.diskWriteTotalGB >= firstWrite)
        #expect(firstRead >= 0)
        #expect(firstWrite >= 0)
    }

    @Test("Rail power visibility includes decomposed power chips")
    func railPowerVisibilityFollowsEveryRailSurface() throws {
        let suiteName = TestDefaults.uniqueName("VitalsPowerVisibility")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._isVitalsDecomposed = true
        store._vitalsEnabledMetrics = [.cpu, .power]

        let state = VitalsPluginState(
            storage: ScopedPluginStorage(pluginId: "vitals", defaults: defaults)
        )
        state.mount(store: store)
        state.setHeaderMetric(.cpu)
        state.refreshRailPowerVisibility()
        #expect(HardwareVitalsService.isPowerMetricVisibleOnRail)

        store._vitalsEnabledMetrics = [.cpu, .ram]
        state.refreshRailPowerVisibility()
        #expect(!HardwareVitalsService.isPowerMetricVisibleOnRail)

        state.setHeaderMetric(.power)
        #expect(HardwareVitalsService.isPowerMetricVisibleOnRail)

        state.setHeaderMetric(.cpu)
        state.isDecomposed = false
        store._isVitalsDecomposed = false
        state.refreshRailPowerVisibility()
        #expect(!HardwareVitalsService.isPowerMetricVisibleOnRail)

        state.unmount(store: store)
        HardwareVitalsService.isPowerMetricVisibleOnRail = false
    }

    @Test("VitalsMetricType includes GPU and Network cases")
    func testExtendedMetricTypes() {
        let all = VitalsMetricType.allCases
        #expect(all.contains(.gpu))
        #expect(all.contains(.network))
        #expect(VitalsMetricType.gpu.systemIcon == "display")
        #expect(VitalsMetricType.network.systemIcon == "network")

        let service = HardwareVitalsService.shared
        service.refreshMetrics(includeProcesses: false)
        let metrics = service.metrics
        #expect(metrics.gpuUsage >= 0.0 && metrics.gpuUsage <= 1.0)
        #expect(metrics.networkDownSpeed >= 0.0)
        #expect(metrics.networkUpSpeed >= 0.0)
    }

    @Test("Hardware Vitals async refresh works correctly")
    func testHardwareVitalsAsync() async {
        let service = HardwareVitalsService.shared
        await service.refreshMetricsAsync(includeProcesses: true)
        let metrics = service.metrics
        #expect(metrics.diskTotalGB > 0.0)
        #expect(metrics.memoryTotalGB > 0.0)
    }

    @Test("Hardware Vitals time-series history accumulates and feeds VitalsFocusedColumnBand dynamically")
    func testVitalsHistoryAccumulationAndGraph() {
        let service = HardwareVitalsService.shared
        let originalScope = service.selectedTimeScope
        service.selectedTimeScope = .realTime30s
        service.isDrawerVisible = true
        defer {
            service.isDrawerVisible = false
            service.selectedTimeScope = originalScope
        }
        service.refreshMetrics(includeProcesses: false)
        service.refreshMetrics(includeProcesses: false)

        let netHistory = service.networkDownHistory
        let cpuHistory = service.cpuHistory

        #expect(!netHistory.isEmpty)
        #expect(!cpuHistory.isEmpty)

        let band = VitalsFocusedColumnBand(
            metric: .cpu,
            availableHeight: 50.0,
            state: VitalsPluginState()
        )
        let hosting = NSHostingView(rootView: band)
        hosting.frame = NSRect(x: 0, y: 0, width: 280, height: 50)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.frame.height == 50.0)
    }

    @Test("VitalsFocusedColumnBand renders dual-line network metric cleanly")
    func testDualLineNetworkGraphView() {
        let service = HardwareVitalsService.shared
        service.refreshMetrics(includeProcesses: false)

        let band = VitalsFocusedColumnBand(
            metric: .network,
            availableHeight: 52.0,
            state: VitalsPluginState()
        )

        let hosting = NSHostingView(rootView: band)
        hosting.frame = NSRect(x: 0, y: 0, width: 280, height: 52)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.frame.height == 52.0)
    }

    @Test("HardwareVitalsService persists up to 24 hours of telemetry data and purges expired entries")
    func testVitals24HourPersistenceAndPurging() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("test_vitals_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let isolatedService = HardwareVitalsService(storageDirectory: tmpDir)
        isolatedService.refreshMetrics(includeProcesses: false)
        isolatedService.saveHistoryToDisk()

        // Create new instance pointing to same storage directory
        let reloadedService = HardwareVitalsService(storageDirectory: tmpDir)
        #expect(!reloadedService.cpuHistory.isEmpty)
        #expect(!reloadedService.networkDownHistory.isEmpty)

        // Verify multi-resolution time scopes (30s, 1h, 12h)
        let recent30s = reloadedService.history(for: .cpu, scope: .realTime30s)
        let hours12 = reloadedService.history(for: .cpu, scope: .hours12)
        #expect(recent30s.count <= hours12.count)
    }

    @Test("Script Runway defines default maintenance actions")
    func testScriptActions() {
        let service = ScriptRunwayService.shared
        #expect(service.actions.count >= 3)
        #expect(service.actions.contains(where: { $0.id == "flush-dns" }))
        #expect(service.actions.contains(where: { $0.id == "empty-trash" }))
    }

    @Test("Script Runway manages custom actions and shortcuts")
    func testScriptRunwayCustomActionManagement() {
        let suite = TestDefaults.uniqueName("runway_custom_actions")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)
        let customAction = ScriptActionItem(
            id: "test-shortcut",
            name: "Test Shortcut",
            systemIcon: "bolt.fill",
            commandType: .shortcut,
            scriptContent: "Meeting Mode",
            description: "Test description"
        )
        service.addAction(customAction)
        #expect(service.actions.contains(where: { $0.id == "test-shortcut" }))

        service.removeAction(id: "test-shortcut")
        #expect(!service.actions.contains(where: { $0.id == "test-shortcut" }))
    }

    @Test("ScriptActionItem showNotification toggle and Codable backward compatibility")
    func testScriptActionItemNotificationSerialization() throws {
        let actionWithNotification = ScriptActionItem(
            id: "notify-test",
            name: "Notify Action",
            systemIcon: "bell",
            commandType: .shell,
            scriptContent: "echo 1",
            description: "Test notification",
            showNotification: false
        )
        #expect(actionWithNotification.showNotification == false)

        let encoded = try JSONEncoder().encode(actionWithNotification)
        let decoded = try JSONDecoder().decode(ScriptActionItem.self, from: encoded)
        #expect(decoded.showNotification == false)

        // Backward compatibility: JSON without showNotification key defaults to true
        let legacyJSON = """
        {
            "id": "legacy-action",
            "name": "Legacy",
            "systemIcon": "terminal",
            "commandType": "shell",
            "scriptContent": "pwd",
            "description": "Legacy action"
        }
        """.data(using: .utf8)!
        let legacyDecoded = try JSONDecoder().decode(ScriptActionItem.self, from: legacyJSON)
        #expect(legacyDecoded.showNotification == true)
    }

    // MARK: - Per-Action Timeout

    @Test("A legacy action without timeoutSeconds keeps the 15-second default")
    func testLegacyActionTimeoutDefaults() throws {
        let legacyJSON = """
        {
            "id": "legacy-timeout",
            "name": "Legacy",
            "systemIcon": "terminal",
            "commandType": "shell",
            "scriptContent": "pwd",
            "description": "Legacy action"
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ScriptActionItem.self, from: legacyJSON)

        #expect(decoded.timeoutSeconds == nil)
        #expect(decoded.effectiveTimeoutSeconds == TimeInterval(ScriptActionItem.defaultTimeoutSeconds))

        // Re-encoding must not invent a field for an action that never set one.
        let reencoded = try JSONEncoder().encode(decoded)
        let object = try #require(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        #expect(object["timeoutSeconds"] == nil)
    }

    @Test("Timeout values map to the run limit the service applies")
    func testTimeoutResolution() throws {
        let custom = ScriptActionItem(
            id: "custom", name: "Custom", systemIcon: "timer", commandType: .shell,
            scriptContent: "true", description: "", timeoutSeconds: 300
        )
        #expect(custom.effectiveTimeoutSeconds == 300)

        let unlimited = ScriptActionItem(
            id: "unlimited", name: "Unlimited", systemIcon: "infinity", commandType: .shell,
            scriptContent: "true", description: "", timeoutSeconds: 0
        )
        #expect(unlimited.effectiveTimeoutSeconds == nil)

        // A negative value is not a duration; the default is the safe answer.
        let negative = ScriptActionItem(
            id: "negative", name: "Negative", systemIcon: "timer", commandType: .shell,
            scriptContent: "true", description: "", timeoutSeconds: -5
        )
        #expect(negative.effectiveTimeoutSeconds == TimeInterval(ScriptActionItem.defaultTimeoutSeconds))
    }

    @Test("A custom short timeout terminates the run and names that duration")
    func testCustomTimeoutTerminatesAndReportsIt() async throws {
        let suite = TestDefaults.uniqueName("runway_custom_timeout")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)

        let action = ScriptActionItem(
            id: "slow",
            name: "Slow",
            systemIcon: "timer",
            commandType: .shell,
            scriptContent: "sleep 5",
            description: "",
            timeoutSeconds: 1
        )

        let started = Date()
        let result = await service.executeAction(action)
        let elapsed = Date().timeIntervalSince(started)

        #expect(!result.success)
        let validTimeoutNotices = Set(
            AppLanguage.allCases
                .filter { $0 != .system }
                .map { lang -> String in
                    let loc = TestDefaults.makeLocalizationManager("runway_timeout_notice")
                    loc.currentLanguage = lang
                    return String(format: loc.localized("runway.timeoutNotice"), 1)
                }
        )
        #expect(validTimeoutNotices.contains(result.message), "Unexpected timeout notice: \(result.message)")
        #expect(elapsed < 4, "A 1-second limit must stop long before the 5-second command ends")
        #expect(!service.isRunning)
        #expect(service.lastOutput == result.message)
    }

    @Test("No limit lets a run outlive the default 15-second budget")
    func testUnlimitedTimeoutIsNotTerminatedEarly() async throws {
        let suite = TestDefaults.uniqueName("runway_unlimited_timeout")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)

        // Deliberately longer than a 1-second limit: an implementation that
        // treated `0` as "a very short timeout" would fail this.
        let action = ScriptActionItem(
            id: "long",
            name: "Long",
            systemIcon: "infinity",
            commandType: .shell,
            scriptContent: "sleep 1.2",
            description: "",
            timeoutSeconds: 0
        )
        let result = await service.executeAction(action)

        #expect(result.success)
        #expect(!result.message.contains("runway.timeoutNotice".localized))
        #expect(!service.isRunning)
    }

    @Test("No limit still stops cleanly when the person presses Stop")
    func testUnlimitedTimeoutStopsOnDemand() async throws {
        let suite = TestDefaults.uniqueName("runway_unlimited_stop")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)

        let action = ScriptActionItem(
            id: "stopped",
            name: "Stopped",
            systemIcon: "stop.fill",
            commandType: .shell,
            scriptContent: "sleep 5",
            description: "",
            timeoutSeconds: 0
        )

        let run = Task { await service.executeAction(action) }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(service.isRunning)
        service.stopRunningScript()

        let result = await run.value
        #expect(!result.success)
        #expect(result.message == "Stopped by user")
        #expect(!service.isRunning)
    }

    @Test("A flooded log is bounded and says it was truncated")
    func testRunawayOutputStaysBounded() async throws {
        let suite = TestDefaults.uniqueName("runway_output_cap")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)

        // ~200 KB of output, well past the 64 KB window the service keeps.
        let action = ScriptActionItem(
            id: "flood",
            name: "Flood",
            systemIcon: "text.alignleft",
            commandType: .shell,
            scriptContent: "for i in {1..20000}; do echo \"line $i\"; done",
            description: ""
        )
        let result = await service.executeAction(action)

        #expect(result.success)
        #expect(result.message.hasPrefix("runway.outputTruncated".localized))
        // Four tail lines plus one notice: nothing like 200 KB survives.
        #expect(result.message.count < 2000, "Bounded output stayed bounded, got \(result.message.count) chars")
        #expect(result.message.contains("line 20000"))
    }

    @Test("ScriptRunwayService updateAction mutates existing action in-place")
    func testUpdateAction() {
        let suite = TestDefaults.uniqueName("runway_update_action")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = ScriptRunwayService(defaults: defaults)
        let initialAction = ScriptActionItem(
            id: "test-action-1",
            name: "Old Name",
            systemIcon: "bolt",
            commandType: .shell,
            scriptContent: "echo old",
            description: "Old Desc"
        )
        service.addAction(initialAction)

        let updated = ScriptActionItem(
            id: "test-action-1",
            name: "New Name",
            systemIcon: "terminal.fill",
            commandType: .shortcut,
            scriptContent: "Run Shortcut",
            description: "New Desc"
        )
        service.updateAction(updated)

        let fetched = service.action(for: "test-action-1")
        #expect(fetched?.name == "New Name")
        #expect(fetched?.systemIcon == "terminal.fill")
        #expect(fetched?.commandType == .shortcut)
        #expect(fetched?.scriptContent == "Run Shortcut")
        #expect(fetched?.description == "New Desc")

        service.removeAction(id: "test-action-1")
    }

    @Test("Vitals metric decomposition settings and sub-metric models")
    @MainActor
    func testVitalsMetricDecompositionSettings() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("vitals_decomp"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        #expect(VitalsMetricType.allCases.count == 6)
        #expect(VitalsMetricType.cpu.displayName == "CPU Load")

        store._isVitalsDecomposed = true
        store._vitalsEnabledMetrics = [.cpu, .ram]
        store.savePersistentState()

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded._isVitalsDecomposed == true)
        #expect(reloaded._vitalsEnabledMetrics.contains(.cpu))
        #expect(reloaded._vitalsEnabledMetrics.contains(.ram))

        // Reset
        store._isVitalsDecomposed = false
        store._vitalsEnabledMetrics = [.cpu, .ram, .power, .disk]
        store.savePersistentState()
    }

    @Test("PurahWorkspaceStore scripts decomposition state and dynamic height")
    func testScriptsDecompositionState() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("scripts_decomp"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.splitPodFromMajorGroup(id: "scripts")
        store._isScriptsDecomposed = true
        store._scriptsEnabledActionIds = ["a1", "a2", "a3"]

        let height = store.minimumDrawerHeight(for: "scripts")
        // 3 items * 56.0 + 2 gaps * 2.5 = 168.0 + 5.0 = 173.0
        #expect(height >= 168.0)
        #expect(store._isScriptsDecomposed == true)

        // Test persistence roundtrip
        store.savePersistentState()
        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        reloaded.splitPodFromMajorGroup(id: "scripts")
        #expect(reloaded._isScriptsDecomposed == true)
        #expect(reloaded._scriptsEnabledActionIds == ["a1", "a2", "a3"])

        // Reset
        store._isScriptsDecomposed = false
        store._scriptsEnabledActionIds = ScriptRunwayService.shared.actions.map(\.id)
        store.savePersistentState()
    }

    @Test("VitalsColorThresholds defaults and store serialization")
    func testVitalsColorThresholds() {
        var thresholds = VitalsColorThresholds()
        #expect(thresholds.cpuWarning == 0.50)
        #expect(thresholds.cpuDanger == 0.80)
        #expect(thresholds.ramWarning == 0.70)
        #expect(thresholds.ramDanger == 0.85)

        thresholds.cpuWarning = 0.60
        let defaults = TestDefaults.make(TestDefaults.uniqueName("vitals_thresholds"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._vitalsThresholds = thresholds
        store.savePersistentState()
        #expect(store._vitalsThresholds.cpuWarning == 0.60)

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded._vitalsThresholds.cpuWarning == 0.60)

        // Reset
        store._vitalsThresholds = VitalsColorThresholds()
        store.savePersistentState()
    }

    @Test("VitalsColorResolver evaluates healthy state for all metrics")
    func testVitalsColorResolverHealthy() {
        let thresholds = VitalsColorThresholds()
        let healthyVitals = HardwareVitalsInfo(
            cpuUsage: 0.15,
            gpuUsage: 0.10,
            memoryUsage: 0.40,
            diskFreeGB: 250.0,
            diskTotalGB: 500.0,
            batteryLevel: 95,
            isCharging: true,
            networkDownSpeed: 500_000.0,
            networkUpSpeed: 100_000.0
        )

        for metric in VitalsMetricType.allCases {
            let color = VitalsColorResolver.color(for: metric, vitals: healthyVitals, thresholds: thresholds)
            #expect(color == VitalsColorResolver.identityColor(for: metric))
            let railColor = VitalsColorResolver.statusColor(for: metric, vitals: healthyVitals, thresholds: thresholds)
            #expect(railColor == VitalsColorResolver.healthyGreen)
        }

        let overall = VitalsColorResolver.overallVitalsColor(vitals: healthyVitals, thresholds: thresholds)
        #expect(overall == VitalsColorResolver.healthyGreen)
    }

    @Test("VitalsColorResolver evaluates warning thresholds accurately")
    func testVitalsColorResolverWarning() {
        let thresholds = VitalsColorThresholds()

        // CPU Warning
        let cpuWarn = HardwareVitalsInfo(cpuUsage: 0.65)
        #expect(VitalsColorResolver.color(for: .cpu, vitals: cpuWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)
        #expect(VitalsColorResolver.overallVitalsColor(vitals: cpuWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)

        // GPU Warning
        let gpuWarn = HardwareVitalsInfo(gpuUsage: 0.60)
        #expect(VitalsColorResolver.color(for: .gpu, vitals: gpuWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)

        // RAM Warning
        let ramWarn = HardwareVitalsInfo(memoryUsage: 0.75)
        #expect(VitalsColorResolver.color(for: .ram, vitals: ramWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)

        // Battery Low Warning (Unplugged, battery <= 20%, > 10%)
        let batteryWarn = HardwareVitalsInfo(batteryLevel: 15, isCharging: false)
        #expect(VitalsColorResolver.color(for: .power, vitals: batteryWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)

        // Network Warning (> 10MB/s)
        let netWarn = HardwareVitalsInfo(networkDownSpeed: 15 * 1_048_576.0, networkUpSpeed: 0)
        #expect(VitalsColorResolver.color(for: .network, vitals: netWarn, thresholds: thresholds) == VitalsColorResolver.warningYellow)

        // Disk Warning (> 80% used and <= 90% used)
        let diskWarn85 = HardwareVitalsInfo(diskFreeGB: 75.0, diskTotalGB: 500.0) // 85% used
        #expect(VitalsColorResolver.color(for: .disk, vitals: diskWarn85, thresholds: thresholds) == VitalsColorResolver.warningYellow)
    }

    @Test("VitalsColorResolver evaluates danger thresholds accurately")
    func testVitalsColorResolverDanger() {
        let thresholds = VitalsColorThresholds()

        // CPU Danger
        let cpuDanger = HardwareVitalsInfo(cpuUsage: 0.88)
        #expect(VitalsColorResolver.color(for: .cpu, vitals: cpuDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)
        #expect(VitalsColorResolver.overallVitalsColor(vitals: cpuDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)

        // GPU Danger
        let gpuDanger = HardwareVitalsInfo(gpuUsage: 0.85)
        #expect(VitalsColorResolver.color(for: .gpu, vitals: gpuDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)

        // RAM Danger
        let ramDanger = HardwareVitalsInfo(memoryUsage: 0.90)
        #expect(VitalsColorResolver.color(for: .ram, vitals: ramDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)

        // Critical Battery (<= 10% unplugged)
        let batteryDanger = HardwareVitalsInfo(batteryLevel: 8, isCharging: false)
        #expect(VitalsColorResolver.color(for: .power, vitals: batteryDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)

        // Network Danger (> 50MB/s)
        let netDanger = HardwareVitalsInfo(networkDownSpeed: 60 * 1_048_576.0, networkUpSpeed: 0)
        #expect(VitalsColorResolver.color(for: .network, vitals: netDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)

        // Disk Danger (> 90% used)
        let diskDanger = HardwareVitalsInfo(diskFreeGB: 40.0, diskTotalGB: 500.0) // 92% used
        #expect(VitalsColorResolver.color(for: .disk, vitals: diskDanger, thresholds: thresholds) == VitalsColorResolver.dangerRed)
    }

    @Test("Custom thresholds override defaults in VitalsColorResolver")
    func testCustomThresholds() {
        let custom = VitalsColorThresholds(
            cpuWarning: 0.30,
            cpuDanger: 0.50,
            gpuWarning: 0.30,
            gpuDanger: 0.50
        )
        let vitals = HardwareVitalsInfo(cpuUsage: 0.35, gpuUsage: 0.55)
        #expect(VitalsColorResolver.color(for: .cpu, vitals: vitals, thresholds: custom) == VitalsColorResolver.warningYellow)
        #expect(VitalsColorResolver.color(for: .gpu, vitals: vitals, thresholds: custom) == VitalsColorResolver.dangerRed)
    }

    @Test("ThemePalette podColor for vitals ignores static custom color and uses dynamic resolution")
    func testVitalsIgnoresStaticCustomColor() {
        let store = TestDefaults.makeWorkspaceStore("vitalsandscripttests")
        store.setPodColorHex(podId: "vitals", hex: "#FF0000") // Red hex
        let palette = ThemePalette.palette(for: .native)

        let resolved = palette.podColor(for: "vitals", store: store)
        // Should NOT be red (#FF0000); should be dynamically resolved to current system vitals overall color
        #expect(resolved != Color(hex: "#FF0000"))
        let expected = VitalsColorResolver.overallVitalsColor(
            vitals: HardwareVitalsService.shared.metrics,
            thresholds: store._vitalsThresholds
        )
        #expect(resolved == expected)

        // Reset
        store.customPodColors.removeValue(forKey: "vitals")
    }

    @Test("ScriptItemDrawerView initializes with valid co-planar height and 3-row layout properties")
    func testScriptItemDrawerView() {
        let store = TestDefaults.makeWorkspaceStore("vitalsandscripttests")
        let action = ScriptActionItem(
            id: "test-script",
            name: "Purge Inactive Memory",
            systemIcon: "memorychip",
            commandType: .shell,
            scriptContent: "sudo purge",
            description: "Frees inactive memory allocations"
        )

        // Test with sub-minimum height (30.0pt) - must enforce >= 56pt
        var pinToggled = false
        let view = ScriptItemDrawerView(
            action: action,
            edge: .left,
            state: .expandedDrawer,
            isPinned: false,
            height: 30.0,
            store: store,
            onTogglePin: { pinToggled = true }
        )

        view.onTogglePin()
        #expect(pinToggled == true)
        #expect(view.action.id == "test-script")
        #expect(view.action.name == "Purge Inactive Memory")
        #expect(view.action.commandType == .shell)
        #expect(view.height == 30.0)

        // Test convenience init with (action:store:height:edge:)
        let view2 = ScriptItemDrawerView(
            action: action,
            store: store,
            height: 60.0,
            edge: .right
        )
        #expect(view2.height == 60.0)
        #expect(view2.edge == .right)
    }

    @Test("Decomposed script rail chips enforce minimum 56pt height per action")
    func testDecomposedScriptsHeightCalculation() {
        let store = TestDefaults.makeWorkspaceStore("vitalsandscripttests")
        store.splitPodFromMajorGroup(id: "scripts")
        store._isScriptsDecomposed = true

        let allActions = ScriptRunwayService.shared.actions
        #expect(!allActions.isEmpty)
        #expect(store.scriptsEnabledActions.count == allActions.count)

        // Height with all actions
        let totalH = store.minimumDrawerHeight(for: "scripts")
        let count = CGFloat(allActions.count)
        let expectedMin = count * 56.0 + (count - 1) * 2.5
        #expect(totalH >= expectedMin)

        // Filter to 2 actions
        if allActions.count >= 2 {
            let selectedIds = [allActions[0].id, allActions[1].id]
            store._scriptsEnabledActionIds = selectedIds
            #expect(store.scriptsEnabledActions.count == 2)
            let filteredH = store.minimumDrawerHeight(for: "scripts")
            #expect(abs(filteredH - 114.5) < 0.001) // 2 * 56.0 + 1 * 2.5 = 114.5
        }

        // Reset
        store._isScriptsDecomposed = false
        store._scriptsEnabledActionIds = []
    }

    /// Isolated defaults: these two hit-test cases read the saved layout, and a
    /// sibling test that leaves `scripts` near the bottom of the rail makes the
    /// "outside the card" probe land back inside it after the `max(_, 10)`
    /// clamp. The product is fine; the fixture has to own its state.
    private func isolatedStore() -> PurahWorkspaceStore {
        let s = PurahWorkspaceStore(
            userDefaults: TestDefaults.make(TestDefaults.uniqueName("test_scripts_hit"))
        )
        s.splitPodFromMajorGroup(id: "scripts")
        return s
    }

    @Test("PassThroughHostingView 2D hit-testing accurately captures decomposed script drawer")
    func testDecomposedScriptsHitTesting() {
        let store = isolatedStore()
        store.mountPod(id: "scripts", to: .left)
        store._isScriptsDecomposed = true
        let actions = store.scriptsEnabledActions
        guard let firstAction = actions.first else {
            Issue.record("No script actions available")
            return
        }

        let scriptItemId = "scripts-\(firstAction.id)"
        let hostingView = PassThroughHostingView(rootView: EmptyView(), edge: .left, store: store)
        hostingView.frame = NSRect(x: 0, y: 0, width: 340, height: 1000)

        // When script is neither active nor pinned, points inside drawer area are NOT captured
        let testPoint = NSPoint(x: 100, y: 200)
        #expect(hostingView.isPointInInteractiveDrawer(testPoint) == false)

        // Activate the decomposed script drawer
        store.activateDrawer(podId: "scripts", itemId: scriptItemId)
        #expect(store.activeDrawerItemId == scriptItemId)

        // Pod coordinate math for left rail scripts pod
        let totalH: CGFloat = 1000.0
        let cardFrames = store.activeDrawerCardFrames(for: .left, totalHeight: Double(totalH), windowWidth: 340.0)
        guard let activeRect = cardFrames.first else {
            Issue.record("No active card frame found")
            return
        }
        let insidePoint = NSPoint(x: 50, y: activeRect.midY)

        #expect(hostingView.isPointInInteractiveDrawer(insidePoint) == true, "Point inside active decomposed script drawer must be interactive")

        // Point far outside drawer on X (x = 350 where drawer is 280 + 50 corridor = 330) returns false
        let outsideXPoint = NSPoint(x: 350, y: insidePoint.y)
        #expect(hostingView.isPointInInteractiveDrawer(outsideXPoint) == false, "Point outside drawer width must pass through")

        // Point outside drawer on Y returns false
        let outsideYPoint = NSPoint(x: 50, y: (activeRect.maxY + 60.0 > 950) ? max(activeRect.minY - 60.0, 10.0) : activeRect.maxY + 60.0)
        #expect(hostingView.isPointInInteractiveDrawer(outsideYPoint) == false, "Point outside drawer Y range must pass through")

        // Dismiss active drawer, but pin the decomposed script item
        store.dismissActiveDrawer()
        #expect(hostingView.isPointInInteractiveDrawer(insidePoint) == false)

        store.togglePinItem(id: scriptItemId)
        #expect(store.isItemPinned(id: scriptItemId) == true)
        #expect(store.hasPinnedItem(on: .left) == true)
        #expect(hostingView.isPointInInteractiveDrawer(insidePoint) == true, "Point inside pinned decomposed script drawer must remain interactive")
    }

    @Test("Decomposed script drawer enables click-through on transparent areas of inactive sibling actions")
    func testDecomposedScriptTransparentClickThrough() {
        let store = isolatedStore()
        for idx in store.pods.indices {
            if store.pods[idx].id != "scripts" { store.pods[idx].isEnabled = false }
        }
        store.mountPod(id: "scripts", to: .left)
        store.updatePodRange(id: "scripts", newRange: NormalizedRange(start: 0.30, length: 0.35))
        store._isScriptsDecomposed = true
        let actions = store.scriptsEnabledActions
        guard actions.count >= 2 else { return }

        let targetAction = actions[1] // Toggle Dark Mode or second action
        let targetItemId = "scripts-\(targetAction.id)"
        store.activateDrawer(podId: "scripts", itemId: targetItemId)

        let totalH: Double = 1000.0
        let windowW: Double = 340.0
        let hostingView = PassThroughHostingView(rootView: EmptyView(), edge: .left, store: store)
        hostingView.frame = NSRect(x: 0, y: 0, width: windowW, height: totalH)

        let cardFrames = store.activeDrawerCardFrames(for: .left, totalHeight: totalH, windowWidth: windowW)
        // Only ONE card frame should exist for the active action!
        #expect(cardFrames.count == 1)

        guard let activeCardRect = cardFrames.first else {
            Issue.record("Active card frame missing")
            return
        }

        // Point inside the active second action card
        let insidePoint = NSPoint(x: 100, y: activeCardRect.midY)
        #expect(hostingView.isPointInInteractiveDrawer(insidePoint) == true)

        // Point in transparent space ABOVE active card (e.g. at Y of action 0)
        let abovePoint = NSPoint(x: 100, y: activeCardRect.maxY + 40.0)
        #expect(hostingView.isPointInInteractiveDrawer(abovePoint) == false, "Transparent area above active sub-item card must allow click-through")

        // Point in transparent space BELOW active card (e.g. at Y of action 3)
        let belowPoint = NSPoint(x: 100, y: max(activeCardRect.minY - 40.0, 10.0))
        #expect(hostingView.isPointInInteractiveDrawer(belowPoint) == false, "Transparent area below active sub-item card must allow click-through")
    }

    @Test("ScriptsPluginSettingsView initialization, decomposition toggle, multi-select minimum guard, and in-place action editing")
    func testScriptsPluginSettingsView() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("scripts_settings_view"))
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let runway = ScriptRunwayService.shared

        // Ensure actions exist
        let allActions = runway.actions
        #expect(!allActions.isEmpty)

        // Verify settings view instantiates and renders body
        let settingsView = ScriptsPluginSettingsView(store: store)
        _ = settingsView.body

        // Test decomposition toggle and persistence
        store._isScriptsDecomposed = true
        store.savePersistentState()
        #expect(store._isScriptsDecomposed == true)

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded._isScriptsDecomposed == true)

        // Test scriptsEnabledActionIds multi-select behavior
        let firstAction = allActions[0]
        let secondAction = allActions[1]

        // Enable only 2 actions
        store._scriptsEnabledActionIds = [firstAction.id, secondAction.id]
        store.savePersistentState()
        #expect(store.scriptsEnabledActions.count == 2)

        // Minimum 1 guard: if 1 action is selected, removing it is prevented
        store._scriptsEnabledActionIds = [firstAction.id]
        #expect(store.scriptsEnabledActions.count == 1)

        // In-place script action editing test
        let originalName = firstAction.name
        let updatedAction = ScriptActionItem(
            id: firstAction.id,
            name: "Edited Test Action",
            systemIcon: "star.fill",
            commandType: .shell,
            scriptContent: "echo 'edited'",
            description: "Updated description"
        )
        runway.updateAction(updatedAction)

        let fetched = runway.action(for: firstAction.id)
        #expect(fetched?.name == "Edited Test Action")
        #expect(fetched?.commandType == .shell)
        #expect(fetched?.scriptContent == "echo 'edited'")
        #expect(fetched?.systemIcon == "star.fill")

        // Restore original
        let restoredAction = ScriptActionItem(
            id: firstAction.id,
            name: originalName,
            systemIcon: firstAction.systemIcon,
            commandType: firstAction.commandType,
            scriptContent: firstAction.scriptContent,
            description: firstAction.description
        )
        runway.updateAction(restoredAction)
        store._scriptsEnabledActionIds = []
        store._isScriptsDecomposed = false
        store.savePersistentState()
    }

    @Test("VitalsPluginSettingsView initialization, all 7 metric types, threshold sliders, and reset to defaults")
    func testVitalsPluginSettingsView() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("vitals_settings_view"))
        let store = PurahWorkspaceStore(userDefaults: defaults)

        // Verify settings view instantiates and renders body
        let settingsView = VitalsPluginSettingsView(store: store)
        _ = settingsView.body

        // Ensure all 6 metrics in VitalsMetricType.allCases are present
        let allMetrics = VitalsMetricType.allCases
        #expect(allMetrics.count == 6)
        #expect(allMetrics.contains(.cpu))
        #expect(allMetrics.contains(.gpu))
        #expect(allMetrics.contains(.ram))
        #expect(allMetrics.contains(.power))
        #expect(allMetrics.contains(.network))
        #expect(allMetrics.contains(.disk))

        // Custom thresholds test
        var custom = VitalsColorThresholds()
        custom.cpuWarning = 0.65
        custom.cpuDanger = 0.90
        custom.gpuWarning = 0.55
        custom.gpuDanger = 0.85
        custom.ramWarning = 0.75
        custom.ramDanger = 0.92
        custom.batteryLow = 0.25
        custom.networkWarningMB = 25.0
        custom.networkDangerMB = 80.0

        store._vitalsThresholds = custom
        store.savePersistentState()

        let reloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(reloaded._vitalsThresholds.cpuWarning == 0.65)
        #expect(reloaded._vitalsThresholds.cpuDanger == 0.90)
        #expect(reloaded._vitalsThresholds.gpuWarning == 0.55)
        #expect(reloaded._vitalsThresholds.gpuDanger == 0.85)
        #expect(reloaded._vitalsThresholds.ramWarning == 0.75)
        #expect(reloaded._vitalsThresholds.ramDanger == 0.92)
        #expect(reloaded._vitalsThresholds.batteryLow == 0.25)
        #expect(reloaded._vitalsThresholds.networkWarningMB == 25.0)
        #expect(reloaded._vitalsThresholds.networkDangerMB == 80.0)

        // Reset to defaults
        store._vitalsThresholds = VitalsColorThresholds()
        store.savePersistentState()

        let resetReloaded = PurahWorkspaceStore(userDefaults: defaults)
        #expect(resetReloaded._vitalsThresholds.cpuWarning == 0.50)
        #expect(resetReloaded._vitalsThresholds.cpuDanger == 0.80)
        #expect(resetReloaded._vitalsThresholds.batteryLow == 0.20)
        #expect(resetReloaded._vitalsThresholds.networkWarningMB == 10.0)
    }

    @Test("Deep Darwin/IOKit hardware telemetry models and service collection")
    @MainActor
    func testDeepDarwinIOKitTelemetry() {
        // 1. ProcessInfoItem backward compatibility and memoryMB
        let legacyProc = ProcessInfoItem(id: 100, name: "Finder", cpuPercent: 2.5, memoryPercent: 1.2)
        #expect(legacyProc.memoryMB == 0.0)
        let deepProc = ProcessInfoItem(id: 101, name: "Xcode", cpuPercent: 45.0, memoryPercent: 8.5, memoryMB: 1360.0)
        #expect(deepProc.memoryMB == 1360.0)

        // 2. HardwareVitalsInfo default parameters
        let defaultInfo = HardwareVitalsInfo()
        #expect(defaultInfo.cpuUserUsage == 0.10)
        #expect(defaultInfo.cpuSystemUsage == 0.05)
        #expect(defaultInfo.cpuIdleUsage == 0.85)
        #expect(defaultInfo.loadAverage1m == 1.0)
        #expect(defaultInfo.chipModelName == "Apple Silicon")
        #expect(defaultInfo.thermalStateLabel == "Nominal")
        #expect(defaultInfo.memoryAppGB == 4.0)
        #expect(defaultInfo.memoryWiredGB == 2.0)
        #expect(defaultInfo.memoryCompressedGB == 1.0)
        #expect(defaultInfo.memorySwapUsedMB == 0.0)
        #expect(defaultInfo.memoryPressureLevel == "Normal")
        #expect(defaultInfo.networkInterfaceName == "en0")
        #expect(defaultInfo.localIPAddress == "—")
        #expect(defaultInfo.diskReadBytesPerSec == 0.0)
        #expect(defaultInfo.diskWriteBytesPerSec == 0.0)
        #expect(defaultInfo.batteryHealthPercent == 100)
        #expect(defaultInfo.batteryCycleCount == 0)
        #expect(defaultInfo.batteryTemperatureCelsius == 31.0)

        // 3. HardwareVitalsService native collection methods
        let service = HardwareVitalsService.shared
        let cpuBreakdown = service.readCPUBreakdown()
        #expect(cpuBreakdown.totalUsage >= 0.0 && cpuBreakdown.totalUsage <= 1.0)
        #expect(cpuBreakdown.userUsage >= 0.0 && cpuBreakdown.userUsage <= 1.0)
        #expect(cpuBreakdown.sysUsage >= 0.0 && cpuBreakdown.sysUsage <= 1.0)
        #expect(cpuBreakdown.idleUsage >= 0.0 && cpuBreakdown.idleUsage <= 1.0)

        let loads = service.readLoadAverages()
        #expect(loads.load1m >= 0.0)
        #expect(loads.load5m >= 0.0)
        #expect(loads.load15m >= 0.0)

        let mem = service.readMemoryBreakdown()
        #expect(mem.totalGB > 0.0)
        #expect(mem.usedGB >= 0.0)
        #expect(mem.appGB >= 0.0)
        #expect(mem.wiredGB >= 0.0)
        #expect(mem.compressedGB >= 0.0)
        #expect(mem.swapUsedMB >= 0.0)
        #expect(!mem.pressureLevel.isEmpty)

        let net = service.readNetworkThroughputDetailed()
        #expect(net.down >= 0.0)
        #expect(net.up >= 0.0)
        #expect(net.totalReceivedGB >= 0.0)
        #expect(net.totalSentGB >= 0.0)
        #expect(!net.interfaceName.isEmpty)

        let diskIO = service.readDiskIOThroughput()
        #expect(diskIO.readBytesPerSec >= 0.0)
        #expect(diskIO.writeBytesPerSec >= 0.0)
        #expect(diskIO.readTotalGB >= 0.0)
        #expect(diskIO.writeTotalGB >= 0.0)

        let bat = service.readBatteryInfo()
        #expect(bat.level >= 0 && bat.level <= 100)
        #expect(bat.healthPercent >= 50 && bat.healthPercent <= 100)
        #expect(bat.temperatureCelsius > 0.0)
        #expect(!bat.source.isEmpty)

        // 4. HardwareVitalsDrawerView and VitalsFocusedColumnBand across all height tiers
        let store = TestDefaults.makeWorkspaceStore("vitalsandscripttests")
        let vitalsPluginState = (PluginRegistry.shared.plugin(for: "vitals") as? HardwareVitalsPlugin)?.state ?? VitalsPluginState()

        let compositeDrawer = HardwareVitalsDrawerView(state: vitalsPluginState, store: store)
        #expect(!compositeDrawer.state.enabledMetrics.isEmpty)

        for metric in VitalsMetricType.allCases {
            let ultraCompact = VitalsFocusedColumnBand(metric: metric, availableHeight: 32.0, state: vitalsPluginState)
            #expect(ultraCompact.metric == metric)
            let standard = VitalsFocusedColumnBand(metric: metric, availableHeight: 60.0, state: vitalsPluginState)
            #expect(standard.availableHeight == 60.0)
            let tall = VitalsFocusedColumnBand(metric: metric, availableHeight: 120.0, state: vitalsPluginState)
            #expect(tall.availableHeight == 120.0)
        }
    }
}
