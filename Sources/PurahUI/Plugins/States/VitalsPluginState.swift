// Sources/PurahUI/Plugins/States/VitalsPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import PurahCore

public enum VitalsPublicIPState: Sendable, Equatable {
    case idle
    case loading
    case loaded(String)
    case failed
}

@Observable
@MainActor
public final class VitalsPluginState: Sendable {
    public var isDecomposed: Bool
    public var maxRailMetrics: Int
    public var enabledMetrics: [VitalsMetricType]
    public var thresholds: VitalsColorThresholds
    public var batteryAlertConfig: BatteryChargeAlertConfig
    public var pingTarget: VitalsPingTarget
    public private(set) var samplingIntervalSeconds: Int
    /// Which dashboard the body shows. It lives here, not in the drawer's
    /// view state, because the tabs moved into the header — a different view
    /// that has to read and write the same selection.
    public var dashboardTab: VitalsDashboardTab = .overview
    /// Which reading the header pill reports. Picking one is the header's job;
    /// the drawer's own numbers stay unchanged.
    public var headerMetric: VitalsMetricType
    /// Which metric the Processes inspector sorts and draws. Like
    /// `headerMetric`, this is a control selection, not disposable view state.
    public var processSortMetric: ProcessSortMetric
    /// Ephemeral in-memory freeze for inspecting the process list without rows
    /// jumping under the pointer. Intentionally never persisted to UserDefaults.
    public var isProcessListPaused: Bool = false
    public var frozenProcesses: [ProcessInfoItem] = []
    public var isProcessSearchPresented: Bool = false
    public var processSearchText: String = ""
    /// Ephemeral two-step kill arming guard so a live-reordering process row
    /// cannot be terminated by a single accidental click. Never persisted.
    public private(set) var armedKillProcessID: Int32? = nil
    public var publicIPState: VitalsPublicIPState = .idle
    /// One range per dashboard. A tab compares several metrics against the
    /// same window, so the range belongs to the page, not to each band.
    /// "Never chosen" resolves to the default one-hour view; the Overview
    /// always reads 30 s directly.
    public private(set) var dashboardScopes: [VitalsDashboardTab: VitalsTimeScope]
    public let storage: any PurahPluginStorage
    public let vitalsService: HardwareVitalsService

    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?

    public var metrics: HardwareVitalsInfo {
        vitalsService.metrics
    }

    public var cpuHistory: [VitalsHistoryPoint] { vitalsService.cpuHistory }
    public var gpuHistory: [VitalsHistoryPoint] { vitalsService.gpuHistory }
    public var ramHistory: [VitalsHistoryPoint] { vitalsService.ramHistory }
    public var powerHistory: [VitalsHistoryPoint] { vitalsService.powerHistory }
    public var networkDownHistory: [VitalsHistoryPoint] { vitalsService.networkDownHistory }
    public var networkUpHistory: [VitalsHistoryPoint] { vitalsService.networkUpHistory }
    public var diskHistory: [VitalsHistoryPoint] { vitalsService.diskHistory }

    /// The on-rail chip count is bounded to 2…4.
    ///
    /// The floor is ergonomic: a single 56pt telemetry chip on the bezel is not
    /// a sensor strip, it is a button. The ceiling is the number of metrics a
    /// glance can actually resolve — beyond four the chips shrink toward the
    /// §5 minimum and the values stop being readable at a glance.
    ///
    /// Both ends are enforced here rather than only in the slider, because the
    /// stored value outlives the UI that wrote it: settings saved while the
    /// slider allowed 6 would otherwise stay at 6 forever.
    public static let railMetricRange: ClosedRange<Int> = 2...4
    public static let samplingIntervalOptions = [1, 2, 5]

    public func setMaxRailMetrics(_ count: Int) {
        let clamped = min(max(count, Self.railMetricRange.lowerBound), Self.railMetricRange.upperBound)
        maxRailMetrics = clamped
        storage.set(clamped, forKey: "maxRailMetrics")
    }

    public func setSamplingInterval(_ seconds: Int) {
        let resolved = Self.samplingIntervalOptions.contains(seconds) ? seconds : 1
        samplingIntervalSeconds = resolved
        storage.set(resolved, forKey: "samplingIntervalSeconds")
    }

    public func setHeaderMetric(_ metric: VitalsMetricType) {
        headerMetric = metric
        storage.set(metric.rawValue, forKey: "headerMetric")
        refreshRailPowerVisibility()
    }

    public func setProcessSortMetric(_ metric: ProcessSortMetric) {
        processSortMetric = metric
        storage.set(metric.rawValue, forKey: "processSortMetric")
    }

    public func toggleProcessListPause(currentProcesses: [ProcessInfoItem]) {
        if isProcessListPaused {
            resumeProcessList()
        } else {
            frozenProcesses = currentProcesses
            isProcessListPaused = true
        }
    }

    public func resumeProcessList() {
        isProcessListPaused = false
        frozenProcesses = []
    }

    public func displayedProcesses(live: [ProcessInfoItem]) -> [ProcessInfoItem] {
        isProcessListPaused ? frozenProcesses : live
    }

    public func filteredProcesses(live: [ProcessInfoItem]) -> [ProcessInfoItem] {
        Self.filterProcesses(displayedProcesses(live: live), query: processSearchText)
    }

    public static func filterProcesses(
        _ processes: [ProcessInfoItem],
        query: String
    ) -> [ProcessInfoItem] {
        let prepared = FuzzySearchEngine.PreparedQuery(query)
        guard !prepared.isEmpty else { return processes }
        return processes.filter { proc in
            FuzzySearchEngine.match(prepared: prepared, in: proc.name).matched
                || FuzzySearchEngine.match(prepared: prepared, in: String(proc.id)).matched
        }
    }

    public func clearProcessSearch() {
        processSearchText = ""
        isProcessSearchPresented = false
    }

    public func removeFrozenProcess(pid: Int32) {
        frozenProcesses.removeAll { $0.id == pid }
    }

    /// Two-step safety arming for inline process kill buttons.
    /// Returns `false` on the first tap (armed) and `true` on the second tap (confirmed).
    public func armOrConfirmProcessKill(pid: Int32) -> Bool {
        if armedKillProcessID == pid {
            armedKillProcessID = nil
            return true
        }
        armedKillProcessID = pid
        return false
    }

    public func disarmProcessKill(pid: Int32? = nil) {
        if let pid {
            if armedKillProcessID == pid {
                armedKillProcessID = nil
            }
        } else {
            armedKillProcessID = nil
        }
    }

    public func setBatteryAlertConfig(_ config: BatteryChargeAlertConfig) {
        batteryAlertConfig = config
        storage.setCodable(config, forKey: "batteryChargeAlertConfig")
        boundStore?._vitalsBatteryAlertConfig = config
        refreshRailPowerVisibility()
    }

    public func setPingTarget(_ target: VitalsPingTarget) {
        pingTarget = target
        storage.setCodable(target, forKey: "pingTarget")
        VitalsWiFiService.shared.setPingTarget(target)
    }

    public func fetchPublicIP(using fetcher: VitalsPublicIPFetcher = .live) async {
        guard publicIPState != .loading else { return }
        publicIPState = .loading
        do {
            let ip = try await fetcher.fetch()
            publicIPState = .loaded(ip)
        } catch {
            publicIPState = .failed
        }
    }

    public func scope(for tab: VitalsDashboardTab) -> VitalsTimeScope {
        switch tab {
        case .overview, .processes:
            return .realTime30s
        case .compute, .io, .power:
            return dashboardScopes[tab] ?? .hour1
        }
    }

    public func setScope(_ scope: VitalsTimeScope, for tab: VitalsDashboardTab) {
        switch tab {
        case .overview, .processes:
            return
        case .compute, .io, .power:
            dashboardScopes[tab] = scope
        }
        persistScopes()
    }

    /// A metric reads the window of the page it lives on. The stepped chips
    /// still call this shape, and they must follow the same page-wide choice
    /// as the composite drawer.
    public func scope(for metric: VitalsMetricType) -> VitalsTimeScope {
        scope(for: Self.dashboardTab(for: metric))
    }

    public func setScope(_ scope: VitalsTimeScope, for metric: VitalsMetricType) {
        setScope(scope, for: Self.dashboardTab(for: metric))
    }

    private func persistScopes() {
        // Persist raw strings, one page at a time. Decoding a typed enum map
        // fails whole if a single stored value predates a range rename, which
        // silently resets every page's choice. A string map can drop just the
        // entry that no longer resolves.
        let encoded = Dictionary(
            uniqueKeysWithValues: dashboardScopes.map { ($0.key.rawValue, $0.value.rawValue) }
        )
        storage.setCodable(encoded, forKey: "dashboardScopes")
    }

    public static func dashboardTab(for metric: VitalsMetricType) -> VitalsDashboardTab {
        switch metric {
        case .cpu, .gpu, .ram: return .compute
        case .network, .disk: return .io
        case .power: return .power
        }
    }

    public init(
        storage: (any PurahPluginStorage)? = nil,
        vitalsService: HardwareVitalsService = .shared
    ) {
        self.vitalsService = vitalsService
        let resolvedStorage: any PurahPluginStorage
        if let storage = storage {
            resolvedStorage = storage
        } else if PurahWorkspaceStore.isTestingEnvironment {
            let testDefaults = UserDefaults(suiteName: "test_vitals_state_\(UUID().uuidString)") ?? .standard
            resolvedStorage = ScopedPluginStorage(pluginId: "vitals", defaults: testDefaults)
        } else {
            resolvedStorage = ScopedPluginStorage(pluginId: "vitals")
        }
        self.storage = resolvedStorage
        let storedSamplingInterval = resolvedStorage.int(forKey: "samplingIntervalSeconds")
        let resolvedSamplingInterval = Self.samplingIntervalOptions.contains(storedSamplingInterval)
            ? storedSamplingInterval
            : 1
        self.samplingIntervalSeconds = resolvedSamplingInterval
        if storedSamplingInterval != resolvedSamplingInterval {
            resolvedStorage.set(resolvedSamplingInterval, forKey: "samplingIntervalSeconds")
        }
        if resolvedStorage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = resolvedStorage.bool(forKey: "isDecomposed")
        } else {
            self.isDecomposed = false
        }
        let savedMetrics = resolvedStorage.codable(
            forKey: "enabledMetrics",
            as: [VitalsMetricType].self
        ) ?? [.cpu, .ram, .gpu]
        self.enabledMetrics = savedMetrics
        let storedHeader = resolvedStorage.string(forKey: "headerMetric")
        let resolvedHeader = Self.resolveHeaderMetric(stored: storedHeader, enabledMetrics: savedMetrics)
        self.headerMetric = resolvedHeader
        if storedHeader != resolvedHeader.rawValue {
            resolvedStorage.set(resolvedHeader.rawValue, forKey: "headerMetric")
        }
        let storedProcessSort = resolvedStorage.string(forKey: "processSortMetric")
        let resolvedProcessSort = storedProcessSort.flatMap(ProcessSortMetric.init(rawValue:)) ?? .cpu
        self.processSortMetric = resolvedProcessSort
        if storedProcessSort != resolvedProcessSort.rawValue {
            resolvedStorage.set(resolvedProcessSort.rawValue, forKey: "processSortMetric")
        }
        // Missing means "never configured" → the default of three. A stored value
        // is clamped into the current range, because a settings file written
        // while the slider went up to 6 must not keep the rail at 6 now that
        // the ceiling is 4.
        let savedSlotLimit = resolvedStorage.int(forKey: "maxRailMetrics")
        let clampedLimit = savedSlotLimit > 0
            ? min(max(savedSlotLimit, Self.railMetricRange.lowerBound), Self.railMetricRange.upperBound)
            : 3
        self.maxRailMetrics = clampedLimit
        // Write the clamped value back when the stored one was out of range, so
        // disk and memory agree. Leaving 6 on disk while the app behaves as if
        // it were 4 makes the setting look broken to anyone inspecting or
        // backing up their preferences, and the old value would resurface if a
        // future version widened the range again.
        if savedSlotLimit != clampedLimit {
            resolvedStorage.set(clampedLimit, forKey: "maxRailMetrics")
        }
        self.thresholds = resolvedStorage.codable(forKey: "thresholds", as: VitalsColorThresholds.self) ?? VitalsColorThresholds()
        self.batteryAlertConfig = resolvedStorage.codable(
            forKey: "batteryChargeAlertConfig",
            as: BatteryChargeAlertConfig.self
        ) ?? BatteryChargeAlertConfig()
        self.pingTarget = resolvedStorage.codable(forKey: "pingTarget", as: VitalsPingTarget.self) ?? .cloudflare
        self.dashboardScopes = Self.loadScopes(from: resolvedStorage)
    }

    public func history(for metric: VitalsMetricType) -> [VitalsHistoryPoint] {
        vitalsService.history(for: metric)
    }

    /// Quantized metrics mirror for ambient rail bar rendering so sub-2% idle
    /// fluctuations avoid unnecessary 1 Hz SwiftUI rail redraws.
    public var railMetrics: HardwareVitalsInfo {
        vitalsService.railMetrics
    }

    public func railRatio(for metric: VitalsMetricType) -> Double {
        Self.metricRatio(for: metric, in: railMetrics)
    }

    public func isRailAlerting(for metric: VitalsMetricType) -> Bool {
        let m = railMetrics
        switch metric {
        case .cpu: return m.cpuUsage > thresholds.cpuDanger
        case .ram: return m.memoryUsage > thresholds.ramDanger
        default: return false
        }
    }

    /// The 0…1 fill a rail gauge shows for this metric.
    ///
    /// The header pill picks a metric, and the pod on the rail is its gauge —
    /// so both have to read the same number from the same place. The composite
    /// rail bar and the stepped chips were computing it separately.
    public func ratio(for metric: VitalsMetricType) -> Double {
        Self.metricRatio(for: metric, in: metrics)
    }

    private static func metricRatio(for metric: VitalsMetricType, in m: HardwareVitalsInfo) -> Double {
        switch metric {
        case .cpu: return m.cpuUsage
        case .gpu: return m.gpuUsage
        case .ram: return m.memoryUsage
        case .power: return Double(m.batteryLevel) / 100.0
        case .network: return min((m.networkDownSpeed + m.networkUpSpeed) / 10_485_760.0, 1.0)
        case .disk:
            return m.diskTotalGB > 0 ? (m.diskTotalGB - m.diskFreeGB) / m.diskTotalGB : 0.5
        }
    }

    /// Whether this metric has crossed its danger threshold.
    public func isAlerting(for metric: VitalsMetricType) -> Bool {
        let m = metrics
        switch metric {
        case .cpu: return m.cpuUsage > thresholds.cpuDanger
        case .ram: return m.memoryUsage > thresholds.ramDanger
        default: return false
        }
    }

    public func load() {
        let storedSamplingInterval = storage.int(forKey: "samplingIntervalSeconds")
        let resolvedSamplingInterval = Self.samplingIntervalOptions.contains(storedSamplingInterval)
            ? storedSamplingInterval
            : 1
        samplingIntervalSeconds = resolvedSamplingInterval
        if storedSamplingInterval != resolvedSamplingInterval {
            storage.set(resolvedSamplingInterval, forKey: "samplingIntervalSeconds")
        }
        if storage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = storage.bool(forKey: "isDecomposed")
        } else {
            self.isDecomposed = false
        }
        if let metrics = storage.codable(forKey: "enabledMetrics", as: [VitalsMetricType].self) {
            self.enabledMetrics = metrics
        }
        reconcileHeaderMetric()
        reconcileProcessSortMetric()
        if let thresh = storage.codable(forKey: "thresholds", as: VitalsColorThresholds.self) {
            self.thresholds = thresh
        }
        self.batteryAlertConfig = storage.codable(
            forKey: "batteryChargeAlertConfig",
            as: BatteryChargeAlertConfig.self
        ) ?? BatteryChargeAlertConfig()
        self.pingTarget = storage.codable(forKey: "pingTarget", as: VitalsPingTarget.self) ?? .cloudflare
        self.dashboardScopes = Self.loadScopes(from: storage)
        refreshRailPowerVisibility()
    }

    /// Reads the remembered page ranges tolerantly. Tables written before the
    /// range moved from each metric to each page stored `metricScopes`; lift
    /// the first remembered metric on a page into that page's range.
    private static func loadScopes(
        from storage: any PurahPluginStorage
    ) -> [VitalsDashboardTab: VitalsTimeScope] {
        if let raw = storage.codable(forKey: "dashboardScopes", as: [String: String].self) {
            return Dictionary(
                uniqueKeysWithValues: raw.compactMap { key, value in
                    guard let tab = VitalsDashboardTab(rawValue: key),
                          let scope = VitalsTimeScope(rawValue: value) else { return nil }
                    return (tab, scope)
                }
            )
        }
        if let legacy = storage.codable(forKey: "metricScopes", as: [String: String].self) {
            let scopes: [VitalsMetricType: VitalsTimeScope] = Dictionary(
                uniqueKeysWithValues: legacy.compactMap { key, value in
                    guard let metric = VitalsMetricType(rawValue: key),
                          let scope = VitalsTimeScope(rawValue: value) else { return nil }
                    return (metric, scope)
                }
            )
            var migrated: [VitalsDashboardTab: VitalsTimeScope] = [:]
            for (tab, metrics) in [
                VitalsDashboardTab.compute: [VitalsMetricType.cpu, .gpu, .ram],
                .io: [.network, .disk],
                .power: [.power]
            ] {
                if let scope = metrics.compactMap({ scopes[$0] }).first {
                    migrated[tab] = scope
                }
            }
            return migrated
        }
        return [:]
    }

    public func save() {
        reconcileHeaderMetric()
        reconcileProcessSortMetric()
        storage.set(isDecomposed, forKey: "isDecomposed")
        storage.setCodable(enabledMetrics, forKey: "enabledMetrics")
        storage.setCodable(thresholds, forKey: "thresholds")
        storage.setCodable(batteryAlertConfig, forKey: "batteryChargeAlertConfig")
        storage.setCodable(pingTarget, forKey: "pingTarget")
        storage.set(samplingIntervalSeconds, forKey: "samplingIntervalSeconds")
        persistScopes()
        refreshRailPowerVisibility()
    }

    public func stopPolling() {
        vitalsService.stopMonitoring()
    }

    public func restartMonitoring(interval: TimeInterval) {
        vitalsService.restartMonitoring(interval: interval)
    }

    public func refreshMetrics(includeProcesses: Bool = false) {
        vitalsService.refreshMetrics(includeProcesses: includeProcesses)
    }

    public func resetThresholds() {
        thresholds = VitalsColorThresholds()
        save()
        boundStore?._vitalsThresholds = thresholds
    }

    public func mount(store: PurahWorkspaceStore) {
        let alreadyBound = (boundStore === store)
        self.boundStore = store
        if self.thresholds != store._vitalsThresholds {
            self.thresholds = store._vitalsThresholds
        }
        if self.batteryAlertConfig != store._vitalsBatteryAlertConfig {
            self.batteryAlertConfig = store._vitalsBatteryAlertConfig
        }
        if self.isDecomposed != store._isVitalsDecomposed {
            self.isDecomposed = store._isVitalsDecomposed
        }
        if self.enabledMetrics != store._vitalsEnabledMetrics {
            self.enabledMetrics = store._vitalsEnabledMetrics
        }
        if !alreadyBound {
            VitalsWiFiService.shared.setPingTarget(pingTarget)
        }
        reconcileHeaderMetric()
        refreshRailPowerVisibility()
        if !vitalsService.isMonitoring {
            vitalsService.startMonitoring(
                interval: TimeInterval(samplingIntervalSeconds)
            )
        }
    }

    public func unmount(store: PurahWorkspaceStore) {
        stopPolling()
        vitalsService.stopMonitoring()
        save()
        if boundStore === store {
            boundStore = nil
        }
    }

    private func reconcileHeaderMetric() {
        let resolved = Self.resolveHeaderMetric(
            stored: headerMetric.rawValue,
            enabledMetrics: enabledMetrics
        )
        if headerMetric != resolved {
            headerMetric = resolved
        }
        if storage.string(forKey: "headerMetric") != resolved.rawValue {
            storage.set(resolved.rawValue, forKey: "headerMetric")
        }
    }

    /// Battery telemetry is only cheap to skip when no rail affordance is
    /// currently showing it. Decomposed chips have their own metric list, so
    /// the header metric alone is not enough.
    func refreshRailPowerVisibility() {
        let railMetrics: [VitalsMetricType]
        let railIsDecomposed: Bool
        if let boundStore {
            railMetrics = !boundStore._vitalsEnabledMetrics.isEmpty
                ? boundStore._vitalsEnabledMetrics
                : enabledMetrics
            railIsDecomposed = isDecomposed
                && !boundStore.isInSharedMajorPod(podId: "vitals")
                && boundStore._isVitalsDecomposed
        } else {
            railMetrics = enabledMetrics
            railIsDecomposed = isDecomposed
        }
        HardwareVitalsService.isPowerMetricVisibleOnRail =
            headerMetric == .power
            || (railIsDecomposed && railMetrics.contains(.power))
            || batteryAlertConfig.isUpperEnabled
            || batteryAlertConfig.isLowerEnabled
    }

    private func reconcileProcessSortMetric() {
        let resolved = ProcessSortMetric(rawValue: processSortMetric.rawValue) ?? .cpu
        processSortMetric = resolved
        storage.set(resolved.rawValue, forKey: "processSortMetric")
    }

    private static func resolveHeaderMetric(
        stored: String?,
        enabledMetrics: [VitalsMetricType]
    ) -> VitalsMetricType {
        let decoded = stored.flatMap(VitalsMetricType.init(rawValue:))
        if let decoded, enabledMetrics.contains(decoded) {
            return decoded
        }
        return enabledMetrics.first ?? .cpu
    }
}
