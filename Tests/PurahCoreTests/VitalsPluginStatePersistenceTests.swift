// Tests/PurahCoreTests/VitalsPluginStatePersistenceTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@MainActor
@Suite("Vitals Header Metric Persistence")
struct VitalsPluginStatePersistenceTests {
    private func makeStorage(
        suite: String
    ) throws -> (defaults: UserDefaults, storage: ScopedPluginStorage) {
        let defaults = TestDefaults.make(suite)
        return (
            defaults,
            ScopedPluginStorage(pluginId: "vitals-header-metric", defaults: defaults)
        )
    }

    @Test("No stored metric uses the first enabled metric")
    func testDefaultUsesFirstEnabledMetric() throws {
        let suite = TestDefaults.uniqueName("vitals_header_default")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable([VitalsMetricType.ram, .cpu], forKey: "enabledMetrics")
        let state = VitalsPluginState(storage: storage)

        #expect(state.headerMetric == .ram)
        #expect(storage.string(forKey: "headerMetric") == VitalsMetricType.ram.rawValue)
    }

    @Test("A chosen metric persists immediately and across a new state instance")
    func testChosenMetricPersists() throws {
        let suite = TestDefaults.uniqueName("vitals_header_persist")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable([VitalsMetricType.ram, .gpu], forKey: "enabledMetrics")
        let state = VitalsPluginState(storage: storage)
        state.setHeaderMetric(.gpu)

        #expect(storage.string(forKey: "headerMetric") == VitalsMetricType.gpu.rawValue)
        #expect(VitalsPluginState(storage: storage).headerMetric == .gpu)
    }

    @Test("save persists the selected header metric")
    func testSavePersistsHeaderMetric() throws {
        let suite = TestDefaults.uniqueName("vitals_header_save")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable([VitalsMetricType.ram, .power], forKey: "enabledMetrics")
        let state = VitalsPluginState(storage: storage)
        state.headerMetric = .power
        state.save()

        #expect(VitalsPluginState(storage: storage).headerMetric == .power)
    }

    @Test("A persisted metric that is no longer enabled falls back and is rewritten")
    func testDisabledMetricFallsBack() throws {
        let suite = TestDefaults.uniqueName("vitals_header_disabled")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable([VitalsMetricType.ram, .disk], forKey: "enabledMetrics")
        storage.set(VitalsMetricType.cpu.rawValue, forKey: "headerMetric")

        let state = VitalsPluginState(storage: storage)

        #expect(state.headerMetric == .ram)
        #expect(storage.string(forKey: "headerMetric") == VitalsMetricType.ram.rawValue)
    }

    @Test("A garbage stored metric falls back safely")
    func testGarbageMetricFallsBack() throws {
        let suite = TestDefaults.uniqueName("vitals_header_garbage")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable([VitalsMetricType.network, .power], forKey: "enabledMetrics")
        storage.set("not-a-vitals-metric", forKey: "headerMetric")

        let state = VitalsPluginState(storage: storage)

        #expect(state.headerMetric == .network)
        #expect(storage.string(forKey: "headerMetric") == VitalsMetricType.network.rawValue)
    }

    @Test("No stored process sort uses CPU and writes the default back")
    func testProcessSortDefaultsToCPU() throws {
        let suite = TestDefaults.uniqueName("vitals_process_sort_default")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)

        #expect(state.processSortMetric == .cpu)
        #expect(storage.string(forKey: "processSortMetric") == ProcessSortMetric.cpu.rawValue)
    }

    @Test("A chosen process sort persists immediately and across a remount")
    func testProcessSortPersists() throws {
        let suite = TestDefaults.uniqueName("vitals_process_sort_persist")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        state.setProcessSortMetric(.network)

        #expect(storage.string(forKey: "processSortMetric") == ProcessSortMetric.network.rawValue)
        #expect(VitalsPluginState(storage: storage).processSortMetric == .network)
    }

    @Test("A garbage stored process sort falls back to CPU safely")
    func testProcessSortGarbageFallsBack() throws {
        let suite = TestDefaults.uniqueName("vitals_process_sort_garbage")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.set("not-a-process-sort", forKey: "processSortMetric")

        let state = VitalsPluginState(storage: storage)

        #expect(state.processSortMetric == .cpu)
        #expect(storage.string(forKey: "processSortMetric") == ProcessSortMetric.cpu.rawValue)
    }

    @Test("A never-chosen range defaults to one hour")
    func testScopeDefaultsToOneHour() throws {
        let suite = TestDefaults.uniqueName("vitals_scope_default")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)

        for metric in VitalsMetricType.allCases {
            #expect(state.scope(for: metric) == .hour1)
        }
    }

    @Test("Each page's chosen range persists, and metrics on one page share it")
    func testScopePersistsPerPage() throws {
        let suite = TestDefaults.uniqueName("vitals_scope_persist")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        state.setScope(.hours12, for: .gpu)
        state.setScope(.minutes5, for: .network)

        let reloaded = VitalsPluginState(storage: storage)
        #expect(reloaded.scope(for: .gpu) == .hours12)
        #expect(reloaded.scope(for: .cpu) == .hours12)
        #expect(reloaded.scope(for: .ram) == .hours12)
        #expect(reloaded.scope(for: .network) == .minutes5)
        #expect(reloaded.scope(for: .disk) == .minutes5)
        #expect(reloaded.scope(for: VitalsDashboardTab.power) == .hour1)
    }

    @Test("A legacy map migrates one range per page and drops unknown keys")
    func testLegacyScopeMapMigratesPerPage() throws {
        let suite = TestDefaults.uniqueName("vitals_scope_unknown")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.setCodable(
            ["cpu": "5m", "gpu": "24h", "not-a-metric": "1h"],
            forKey: "metricScopes"
        )

        let state = VitalsPluginState(storage: storage)
        #expect(state.scope(for: .cpu) == .minutes5)
        #expect(state.scope(for: .gpu) == .minutes5)
        #expect(state.scope(for: .network) == .hour1)
    }

    @Test("A scope map written by an earlier build still loads")
    func testScopeMapFromEarlierBuildLoads() throws {
        let suite = TestDefaults.uniqueName("vitals_scope_legacy")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // `VitalsTimeScope` has String raw values, so an earlier build's
        // typed map produced the same JSON as today's string map. One reader
        // covers both shapes.
        storage.setCodable(
            ["cpu": VitalsTimeScope.hours12, "ram": VitalsTimeScope.realTime30s],
            forKey: "metricScopes"
        )

        let state = VitalsPluginState(storage: storage)
        #expect(state.scope(for: .cpu) == .hours12)
        #expect(state.scope(for: .ram) == .hours12)
    }

    @Test("Sampling defaults to one second and is written back")
    func testSamplingDefaultsToOneSecond() throws {
        let suite = TestDefaults.uniqueName("vitals_sampling_default")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)

        #expect(state.samplingIntervalSeconds == 1)
        #expect(storage.int(forKey: "samplingIntervalSeconds") == 1)
    }

    @Test("A chosen sampling interval persists across remount")
    func testSamplingIntervalPersists() throws {
        let suite = TestDefaults.uniqueName("vitals_sampling_persist")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        state.setSamplingInterval(5)

        #expect(storage.int(forKey: "samplingIntervalSeconds") == 5)
        #expect(VitalsPluginState(storage: storage).samplingIntervalSeconds == 5)
    }

    @Test("A garbage sampling interval falls back to one second")
    func testSamplingIntervalGarbageFallsBack() throws {
        let suite = TestDefaults.uniqueName("vitals_sampling_garbage")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        storage.set(17, forKey: "samplingIntervalSeconds")

        let state = VitalsPluginState(storage: storage)

        #expect(state.samplingIntervalSeconds == 1)
        #expect(storage.int(forKey: "samplingIntervalSeconds") == 1)
    }

    @Test("Power dashboard tab button and Battery header metric menu option do not collide")
    func testPowerTabAndBatteryHeaderMetricActionsDoNotCollide() throws {
        let suite = TestDefaults.uniqueName("vitals_header_power_collision")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        let plugin = HardwareVitalsPlugin(state: state)
        let store = TestDefaults.makeWorkspaceStore("vitalspluginstatepersistencetests")
        let pod = store.pods.first { $0.id == "vitals" } ?? store.pods[0]
        let context = PurahPluginContext(
            pod: pod,
            edge: .left,
            railWidth: 8.0,
            slotHeight: 160.0,
            drawerWidth: 400.0,
            isExpanded: true,
            isPinned: false,
            accentColor: .green,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        #expect(state.dashboardTab == .overview)
        #expect(state.headerMetric == .cpu)

        let trailingItems = plugin.headerTrailingItems(context: context)
        let powerTabButton = trailingItems.first { $0.help == VitalsDashboardTab.power.title }
        #expect(powerTabButton != nil)

        if let powerTabActionId = powerTabButton?.id {
            plugin.onHeaderAction(actionId: powerTabActionId, context: context)
        }
        #expect(state.dashboardTab == .power)
        #expect(state.headerMetric == .cpu)

        let accessory = plugin.headerAccessory(context: context)
        let batteryOption = accessory?.menuOptions?.first { $0.title == VitalsMetricType.power.displayName }
        #expect(batteryOption != nil)

        if let batteryMetricActionId = batteryOption?.id {
            plugin.onHeaderAction(actionId: batteryMetricActionId, context: context)
        }
        #expect(state.headerMetric == .power)
        #expect(state.dashboardTab == .power)
    }

    @Test("Pausing freezes the process snapshot, supports sorting and kill removal, and resumes cleanly")
    func testProcessListPauseFreezeSortKillAndResume() throws {
        let suite = TestDefaults.uniqueName("vitals_process_pause_lifecycle")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        let initial = [
            ProcessInfoItem(
                id: 101,
                name: "Compiler",
                cpuPercent: 85.0,
                memoryPercent: 1.5,
                memoryMB: 800,
                networkDownBytesPerSecond: 10_000,
                networkUpBytesPerSecond: 2_000,
                diskReadBytesPerSecond: 1_000_000,
                diskWriteBytesPerSecond: 500_000,
                energyWatts: 3.0
            ),
            ProcessInfoItem(
                id: 202,
                name: "Browser",
                cpuPercent: 12.0,
                memoryPercent: 14.0,
                memoryMB: 7_200,
                networkDownBytesPerSecond: 25_000_000,
                networkUpBytesPerSecond: 3_000_000,
                diskReadBytesPerSecond: 200_000,
                diskWriteBytesPerSecond: 100_000,
                energyWatts: 1.2
            ),
            ProcessInfoItem(
                id: 303,
                name: "Backup",
                cpuPercent: 5.0,
                memoryPercent: 2.0,
                memoryMB: 1_024,
                networkDownBytesPerSecond: 500_000,
                networkUpBytesPerSecond: 50_000,
                diskReadBytesPerSecond: 90_000_000,
                diskWriteBytesPerSecond: 45_000_000,
                energyWatts: 6.4
            )
        ]
        let mutatedLive = [
            ProcessInfoItem(
                id: 999,
                name: "FreshLiveProcess",
                cpuPercent: 99.0,
                memoryPercent: 20.0,
                memoryMB: 10_000
            )
        ]

        #expect(!state.isProcessListPaused)
        #expect(state.displayedProcesses(live: initial).map(\.id) == [101, 202, 303])

        // Pause captures the current snapshot and ignores later live mutations.
        state.toggleProcessListPause(currentProcesses: initial)
        #expect(state.isProcessListPaused)
        #expect(state.frozenProcesses.map(\.id) == [101, 202, 303])
        let frozen = state.displayedProcesses(live: mutatedLive)
        #expect(frozen.map(\.id) == [101, 202, 303])

        // Re-sorting across all 5 ProcessSortMetric dimensions works on the frozen snapshot.
        #expect(ProcessInspectorRanking.ranked(frozen, by: .cpu, limit: 3).first?.id == 101)
        #expect(ProcessInspectorRanking.ranked(frozen, by: .memory, limit: 3).first?.id == 202)
        #expect(ProcessInspectorRanking.ranked(frozen, by: .network, limit: 3).first?.id == 202)
        #expect(ProcessInspectorRanking.ranked(frozen, by: .disk, limit: 3).first?.id == 303)
        #expect(ProcessInspectorRanking.ranked(frozen, by: .power, limit: 3).first?.id == 303)

        // Killing a process while paused immediately drops it from the frozen list.
        state.removeFrozenProcess(pid: 202)
        #expect(state.displayedProcesses(live: mutatedLive).map(\.id) == [101, 303])

        // Resuming clears frozen state and returns to live items immediately.
        state.resumeProcessList()
        #expect(!state.isProcessListPaused)
        #expect(state.frozenProcesses.isEmpty)
        #expect(state.displayedProcesses(live: mutatedLive).map(\.id) == [999])
    }

    @Test("Process list pause state is ephemeral and never persisted to UserDefaults")
    func testProcessListPauseIsEphemeral() throws {
        let suite = TestDefaults.uniqueName("vitals_process_pause_ephemeral")
        let (defaults, storage) = try makeStorage(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = VitalsPluginState(storage: storage)
        state.toggleProcessListPause(currentProcesses: [
            ProcessInfoItem(id: 42, name: "SnapshotApp", cpuPercent: 15.0, memoryPercent: 1.0, memoryMB: 256)
        ])
        state.save()
        #expect(state.isProcessListPaused)
        #expect(state.frozenProcesses.count == 1)

        let reloaded = VitalsPluginState(storage: storage)
        #expect(!reloaded.isProcessListPaused)
        #expect(reloaded.frozenProcesses.isEmpty)
    }
}

