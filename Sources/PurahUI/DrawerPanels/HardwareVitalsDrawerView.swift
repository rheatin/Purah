// Sources/PurahUI/DrawerPanels/HardwareVitalsDrawerView.swift
import SwiftUI
import PurahCore

// MARK: - Dashboard Tab Selection
public enum VitalsDashboardTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case compute
    case io
    case power
    case processes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overview: return "Overview"
        case .compute: return "Compute"
        case .io: return "Net/Disk"
        case .power: return "Power"
        case .processes: return "Procs"
        }
    }

    public var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .compute: return "cpu"
        case .io: return "network"
        case .power: return "bolt.batteryblock.fill"
        case .processes: return "list.bullet.rectangle"
        }
    }
}

struct ProcessBarWidths: Equatable, Sendable {
    let first: Double
    let second: Double

    var total: Double { first + second }

    static let zero = ProcessBarWidths(first: 0, second: 0)
}

enum ProcessBarSplitter {
    static func width(
        value: Double,
        scale: Double,
        trackWidth: Double,
        minimumNonZeroWidth: Double = 2
    ) -> Double {
        let value = finiteNonNegative(value)
        let trackWidth = finiteNonNegative(trackWidth)
        let scale = finiteNonNegative(scale)
        guard value > 0, trackWidth > 0, scale > 0 else { return 0 }

        let proportional = trackWidth * min(value / scale, 1)
        let minimum = min(finiteNonNegative(minimumNonZeroWidth), trackWidth)
        return min(trackWidth, max(proportional, minimum))
    }

    static func widths(
        first: Double,
        second: Double,
        scale: Double,
        trackWidth: Double,
        minimumNonZeroWidth: Double = 2
    ) -> ProcessBarWidths {
        let first = finiteNonNegative(first)
        let second = finiteNonNegative(second)
        let trackWidth = finiteNonNegative(trackWidth)
        let scale = finiteNonNegative(scale)
        let maxInput = max(first, second)
        guard maxInput > 0, trackWidth > 0, scale > 0 else { return .zero }

        // Normalize huge inputs before summing so `1e308 + 1e308` cannot overflow to +Infinity.
        let totalValue = first + second
        let normalizedRatio: Double = totalValue.isFinite
            ? min(totalValue / scale, 1.0)
            : 1.0
        let firstShare: Double = totalValue.isFinite
            ? (first / totalValue)
            : ((first / maxInput) / ((first / maxInput) + (second / maxInput)))

        let minimum = min(finiteNonNegative(minimumNonZeroWidth), trackWidth)
        let nonzeroCount = (first > 0 ? 1.0 : 0.0) + (second > 0 ? 1.0 : 0.0)
        let proportional = trackWidth * normalizedRatio
        let totalWidth = min(
            trackWidth,
            max(proportional, minimum * nonzeroCount)
        )

        guard first > 0, second > 0 else {
            return first > 0
                ? ProcessBarWidths(first: totalWidth, second: 0)
                : ProcessBarWidths(first: 0, second: totalWidth)
        }

        let effectiveMinimum = min(minimum, totalWidth / 2)
        let distributable = max(totalWidth - effectiveMinimum * 2, 0)
        let firstWidth = effectiveMinimum + distributable * firstShare
        let secondWidth = totalWidth - firstWidth
        return ProcessBarWidths(first: firstWidth, second: secondWidth)
    }

    private static func finiteNonNegative(_ value: Double) -> Double {
        value.isFinite ? max(value, 0) : 0
    }
}

enum ProcessMetricThresholds {
    static let cpuWarningPercent = 20.0
    static let cpuDangerPercent = 50.0
    static let memoryWarningPercent = 5.0
    static let memoryDangerPercent = 10.0
    static let networkWarningBytesPerSecond = 5.0 * 1_048_576.0
    static let networkDangerBytesPerSecond = 20.0 * 1_048_576.0
    static let diskWarningBytesPerSecond = 10.0 * 1_048_576.0
    static let diskDangerBytesPerSecond = 50.0 * 1_048_576.0
    static let powerWarningWatts = 1.0
    static let powerDangerWatts = 5.0
}

/// Pure width maths for the per-core heat grid, so the P/E weighting is
/// resolved once and can be tested without a window.
struct VitalsCoreGridMetrics: Equatable, Sendable {
    static let groupGap: CGFloat = 12
    static let intraGroupSpacing: CGFloat = 3
    static let performanceWeight: CGFloat = 1.5

    let performanceWidth: CGFloat
    let efficiencyWidth: CGFloat

    static func resolve(
        availableWidth: CGFloat,
        performanceCount: Int,
        efficiencyCount: Int
    ) -> VitalsCoreGridMetrics? {
        let performance = max(performanceCount, 0)
        let efficiency = max(efficiencyCount, 0)
        let cores = Double(performance) + Double(efficiency)
        guard cores > 0 else { return nil }

        let available = availableWidth.isFinite ? max(availableWidth, 0) : 0
        let isSplit = performance > 0 && efficiency > 0
        let gap = isSplit ? groupGap : 0
        let gaps = CGFloat(max(cores - 1, 0)) * intraGroupSpacing
        let weights = isSplit
            ? (CGFloat(performance) * performanceWeight + CGFloat(efficiency))
            : CGFloat(cores)
        let unit = max((available - gap - gaps) / max(weights, 0.0001), 0)

        if isSplit {
            return VitalsCoreGridMetrics(
                performanceWidth: unit * performanceWeight,
                efficiencyWidth: unit
            )
        }

        // No P/E split: every core in the single group fills the full row width equally.
        return VitalsCoreGridMetrics(
            performanceWidth: performance > 0 ? unit : 0,
            efficiencyWidth: efficiency > 0 ? unit : 0
        )
    }
}

/// One shared vertical scale for a band's rows, so download and upload (or
/// read and write) are drawn against the same ceiling instead of each row
/// normalising to its own maximum.
struct VitalsThroughputDomain: Equatable, Sendable {
    /// A quiet link must look quiet: no band ever draws below 1 MB/s.
    static let floorCeiling: Double = 1_048_576

    let ceiling: Double

    static func ceiling(for maximumBytesPerSecond: Double) -> Double {
        guard maximumBytesPerSecond.isFinite, maximumBytesPerSecond > floorCeiling else {
            return floorCeiling
        }
        var scale = pow(10.0, floor(log10(maximumBytesPerSecond)) - 2)
        while scale > 0 && scale.isFinite {
            for multiplier in [1.0, 2.0, 5.0] {
                let candidate = multiplier * scale
                if !candidate.isFinite {
                    return Double.greatestFiniteMagnitude
                }
                if candidate >= maximumBytesPerSecond {
                    return max(candidate, floorCeiling)
                }
            }
            scale *= 10
        }
        return max(maximumBytesPerSecond, floorCeiling)
    }

    init(maximumBytesPerSecond: Double) {
        self.ceiling = Self.ceiling(for: maximumBytesPerSecond)
    }
}

/// The three directional series that share a metric (`.network` is download,
/// `.disk` is capacity), used by the test seam that renders each row with its
/// own curve.
enum VitalsThroughputSeries: Hashable, Sendable {
    case networkUp
    case diskRead
    case diskWrite
}

private struct VitalsOverviewHover: Equatable {
    let metric: VitalsMetricType
    let index: Int
    let buckets: [VitalsBucket]
    let bucketColors: [Color]?
}

// MARK: - Composite Full Drawer View
public struct HardwareVitalsDrawerView: View {
    public let state: VitalsPluginState
    public let store: PurahWorkspaceStore
    private let service: HardwareVitalsService
    /// Test seam: the overview render tests need deterministic curves, while
    /// the cells' live readings still come from the probe-injected service.
    private let historyOverride: [VitalsMetricType: [VitalsHistoryPoint]]?
    /// Test seam for the rows that share `.network` or `.disk` with another
    /// direction.
    private let throughputOverride: [VitalsThroughputSeries: [VitalsHistoryPoint]]?
    /// Test seam for the Power tab's ribbon readout, which otherwise needs a
    /// pointer.
    let batteryHoverPreview: Int?
    /// Test seam for the ribbon's wall-clock cells.
    let renderNow: Date?
    /// Test seam for the state points behind the ribbon and the battery cell.
    private let batteryStateOverride: [VitalsHistoryPoint]?
    /// Test seam for a hovered column in the Compute bands.
    private let columnHoverPreviews: [VitalsMetricType: Int]
    /// Test seam for the process table, which otherwise needs a live kernel
    /// sample to render a row.
    let processesOverride: [ProcessInfoItem]?
    let keepAwakeService: VitalsKeepAwakeService
    let externalVolumeService: ExternalVolumeService
    let publicIPFetcher: VitalsPublicIPFetcher
    let hardwareControlService: HardwareControlService
    @State private var overviewHover: VitalsOverviewHover?
    @State var hoveredBatteryCell: Int?
    @State var hoveredProcessID: Int32?
    @State var processSearchFocusNonce: Int = 0
    @FocusState var isProcessSearchFocused: Bool

    @Environment(\.colorScheme) var colorScheme

    var vitals: HardwareVitalsService {
        service
    }
    var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var effectiveThresholds: VitalsColorThresholds {
        state.thresholds
    }

    public init(state: VitalsPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
        self.service = .shared
        self.historyOverride = nil
        self.throughputOverride = nil
        self.batteryHoverPreview = nil
        self.renderNow = nil
        self.batteryStateOverride = nil
        self.columnHoverPreviews = [:]
        self.processesOverride = nil
        self.keepAwakeService = .shared
        self.externalVolumeService = .shared
        self.publicIPFetcher = .live
        self.hardwareControlService = .shared
    }

    /// Test seam: a drawer reads one service instance, so a probe-injected
    /// service (for example a desktop with no battery) can be rendered without
    /// touching the app-wide singleton.
    init(
        state: VitalsPluginState,
        store: PurahWorkspaceStore,
        service: HardwareVitalsService,
        keepAwakeService: VitalsKeepAwakeService? = nil,
        externalVolumeService: ExternalVolumeService? = nil,
        publicIPFetcher: VitalsPublicIPFetcher = .live,
        hardwareControlService: HardwareControlService? = nil
    ) {
        self.state = state
        self.store = store
        self.service = service
        self.historyOverride = nil
        self.throughputOverride = nil
        self.batteryHoverPreview = nil
        self.renderNow = nil
        self.batteryStateOverride = nil
        self.columnHoverPreviews = [:]
        self.processesOverride = nil
        self.keepAwakeService = keepAwakeService ?? VitalsKeepAwakeService(
            driver: .init(acquire: { _ in 1 }, release: { _ in })
        )
        self.externalVolumeService = externalVolumeService ?? ExternalVolumeService(
            volumeProvider: { [] },
            notificationCenter: NotificationCenter()
        )
        self.publicIPFetcher = publicIPFetcher
        self.hardwareControlService = hardwareControlService ?? HardwareControlService(
            daemonController: SMCDaemonController(
                status: { .notRegistered },
                register: {},
                unregister: {}
            ),
            transport: SMCHelperXPCTransport(send: { _ in nil }),
            hardwareChargeLimitReader: { nil }
        )
    }

    /// Test seam for render harnesses that need a fixed curve (for example a
    /// constant GPU series) without faking the whole service.
    init(
        state: VitalsPluginState,
        store: PurahWorkspaceStore,
        service: HardwareVitalsService,
        historyOverride: [VitalsMetricType: [VitalsHistoryPoint]],
        throughputOverride: [VitalsThroughputSeries: [VitalsHistoryPoint]] = [:],
        batteryHoverPreview: Int? = nil,
        renderNow: Date? = nil,
        batteryStateOverride: [VitalsHistoryPoint]? = nil,
        columnHoverPreviews: [VitalsMetricType: Int] = [:],
        processesOverride: [ProcessInfoItem]? = nil,
        keepAwakeService: VitalsKeepAwakeService? = nil,
        externalVolumeService: ExternalVolumeService? = nil,
        publicIPFetcher: VitalsPublicIPFetcher = .live,
        hardwareControlService: HardwareControlService? = nil
    ) {
        self.state = state
        self.store = store
        self.service = service
        self.historyOverride = historyOverride
        self.throughputOverride = throughputOverride.isEmpty ? nil : throughputOverride
        self.batteryHoverPreview = batteryHoverPreview
        self.renderNow = renderNow
        self.batteryStateOverride = batteryStateOverride
        self.columnHoverPreviews = columnHoverPreviews
        self.processesOverride = processesOverride
        self.keepAwakeService = keepAwakeService ?? VitalsKeepAwakeService(
            driver: .init(acquire: { _ in 1 }, release: { _ in })
        )
        self.externalVolumeService = externalVolumeService ?? ExternalVolumeService(
            volumeProvider: { [] },
            notificationCenter: NotificationCenter()
        )
        self.publicIPFetcher = publicIPFetcher
        self.hardwareControlService = hardwareControlService ?? HardwareControlService(
            daemonController: SMCDaemonController(
                status: { .notRegistered },
                register: {},
                unregister: {}
            ),
            transport: SMCHelperXPCTransport(send: { _ in nil }),
            hardwareChargeLimitReader: { nil }
        )
    }

    private func columnBuckets(
        _ metric: VitalsMetricType,
        scope: VitalsTimeScope,
        maximumColumns: Int = 60
    ) -> [VitalsBucket] {
        if let points = historyOverride?[metric] {
            return VitalsHistoryBuffer.columns(
                fast: points,
                scope: scope,
                fastResolution: vitals.samplingInterval,
                maximumColumns: maximumColumns
            )
        }
        return vitals.columns(
            for: metric,
            scope: scope,
            maximumColumns: maximumColumns
        )
    }

    private func columnBuckets(
        _ series: VitalsThroughputSeries,
        scope: VitalsTimeScope
    ) -> [VitalsBucket] {
        if let points = throughputOverride?[series] {
            return VitalsHistoryBuffer.columns(
                fast: points,
                scope: scope,
                fastResolution: vitals.samplingInterval
            )
        }
        switch series {
        case .networkUp:
            return vitals.networkUpColumns(scope: scope)
        case .diskRead:
            return vitals.diskReadColumns(scope: scope)
        case .diskWrite:
            return vitals.diskWriteColumns(scope: scope)
        }
    }

    private func availableSpan(_ metric: VitalsMetricType) -> TimeInterval {
        if let points = historyOverride?[metric],
           let oldest = points.map(\.timestamp).min() {
            return max(Date().timeIntervalSince(oldest), 0)
        }
        return vitals.availableSpan(for: metric)
    }

    private func rangeFooter(_ metric: VitalsMetricType, scope: VitalsTimeScope) -> String {
        VitalsColumnFormatting.rangeFooter(
            scope: scope,
            available: availableSpan(metric)
        )
    }

    func detailWithRange(
        _ detail: String,
        metric: VitalsMetricType,
        scope: VitalsTimeScope
    ) -> String {
        let range = VitalsColumnFormatting.duration(scope.durationSeconds)
        return detail.isEmpty ? range : "\(detail) · \(range)"
    }

    func cycleScope(for tab: VitalsDashboardTab) {
        let all = VitalsTimeScope.allCases
        let current = state.scope(for: tab)
        guard let index = all.firstIndex(of: current) else { return }
        state.setScope(all[(index + 1) % all.count], for: tab)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    /// The ribbon records one state per ten-minute bucket, so its availability
    /// is counted in whole cells rather than seconds.
    private var batteryStatePointsForDisplay: [VitalsHistoryPoint] {
        batteryStateOverride ?? vitals.batteryStatePoints
    }

    private func batteryStateCellsForDisplay(
        range: TimeInterval,
        now: Date
    ) -> [VitalsStateCell] {
        if let batteryStateOverride {
            return VitalsStateHistory(points: batteryStateOverride).cells(
                range: range,
                now: now,
                currentState: nil
            )
        }
        return vitals.batteryStateCells(range: range, now: now)
    }

    private func batteryStateAvailableSpan(now: Date = Date()) -> TimeInterval {
        let interval = VitalsStateHistory.interval
        guard let oldest = batteryStatePointsForDisplay.first?.timestamp else {
            return vitals.metrics.batteryIsPresent ? interval : 0
        }
        let currentStart = Date(
            timeIntervalSince1970: floor(now.timeIntervalSince1970 / interval) * interval
        )
        let oldestStart = Date(
            timeIntervalSince1970: floor(oldest.timeIntervalSince1970 / interval) * interval
        )
        let count = max(
            Int((currentStart.timeIntervalSince(oldestStart) / interval).rounded()) + 1,
            1
        )
        return Double(count) * interval
    }

    func batteryRibbonCells(
        scope: VitalsTimeScope,
        now: Date = Date()
    ) -> [VitalsStateCell] {
        let interval = VitalsStateHistory.interval
        let availableCount = max(
            Int((batteryStateAvailableSpan(now: now) / interval).rounded()),
            1
        )
        let selectedCount = max(
            Int((scope.durationSeconds / interval).rounded()),
            1
        )
        let count = min(selectedCount, availableCount)
        return batteryStateCellsForDisplay(
            range: Double(count) * interval,
            now: now
        )
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "vitals") as? HardwareVitalsPlugin)?.state ?? VitalsPluginState()
        self.init(state: pluginState, store: store)
    }

    private func formatSpeed(_ bytesPerSec: Double) -> String {
        VitalsTelemetryFormatter.formatRate(bytesPerSec, style: .spaced)
    }

    private func batteryIcon(level: Int, isCharging: Bool) -> String {
        if isCharging { return "battery.100.bolt" }
        switch level {
        case 0..<20: return "battery.0"
        case 20..<50: return "battery.25"
        case 50..<75: return "battery.50"
        case 75..<95: return "battery.75"
        default: return "battery.100"
        }
    }

    private func thermalColor(for label: String) -> Color {
        let base: Color = {
            switch label.lowercased() {
            case "nominal": return palette.primaryAccent
            case "fair": return VitalsColorResolver.warningYellow
            case "serious": return tokens.warningAccent
            case "critical": return palette.dangerAccent
            default: return palette.primaryAccent
            }
        }()
        return base.adaptiveInk(for: colorScheme)
    }

    public var body: some View {
        let metrics = vitals.metrics
        let cpuColor = VitalsColorResolver.color(for: .cpu, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)
        let gpuColor = VitalsColorResolver.color(for: .gpu, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)
        let ramColor = VitalsColorResolver.color(for: .ram, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)
        let diskColor = VitalsColorResolver.color(for: .disk, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)
        let powerColor = VitalsColorResolver.color(for: .power, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)
        let netColor = VitalsColorResolver.color(for: .network, vitals: metrics, thresholds: effectiveThresholds).adaptiveInk(for: colorScheme)

        PurahAdaptiveTierDrawer(
            tiers: [
                PurahAdaptiveTier(id: "compact", minHeight: 0),
                PurahAdaptiveTier(id: "standard", minHeight: 108),
                PurahAdaptiveTier(id: "immersive", minHeight: 235)
            ]
        ) { tier, h in
            AnyView(
                tierContent(
                    tierId: tier.id,
                    height: h,
                    metrics: metrics,
                    cpuColor: cpuColor,
                    gpuColor: gpuColor,
                    ramColor: ramColor,
                    diskColor: diskColor,
                    powerColor: powerColor,
                    netColor: netColor
                )
            )
        }
        .purahContextMenu(store: store) {
            let payload = HardwareVitalsPlugin.systemSummaryPayload(metrics: metrics)
            var entries: [PurahDropdownEntry] = [
                .item(PurahDropdownItem(
                    id: "vitals-copy-summary",
                    title: "ai.action.copy".localized,
                    systemImage: "doc.on.doc",
                    showsCheckmark: false
                ) {
                    if let text = payload.text {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                    }
                })
            ]
            if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(.separator("vitals-handoff-sep"))
                entries.append(sendTo)
            }
            return entries
        }
        .onAppear {
            vitals.isDrawerVisible = true
            state.mount(store: store)
            if !vitals.isMonitoring {
                vitals.startMonitoring(interval: TimeInterval(state.samplingIntervalSeconds))
            }
        }
        .task {
            // Let the drawer slide-in spring finish before starting disk-volume
            // observation and full macOS process enumeration on the main actor.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, vitals.isDrawerVisible else { return }
            externalVolumeService.startObserving()
            let shouldSampleProcesses = !state.isProcessListPaused
            vitals.setProcessesTabVisible(shouldSampleProcesses)
            state.refreshMetrics(includeProcesses: shouldSampleProcesses)
            if hardwareControlService.registrationStatus == .enabled {
                _ = await hardwareControlService.refreshHelperStatus()
            }
        }
        .onDisappear {
            vitals.isDrawerVisible = false
            externalVolumeService.stopObserving()
            processSearchFocusNonce = 0
            state.clearProcessSearch()
            state.disarmProcessKill()
            state.resumeProcessList()
            vitals.setProcessesTabVisible(false)
        }
    }

    // MARK: - Tier Routing
    /// The tier id decides the presentation; `height` is passed through so
    /// content inside a tier can still refine itself (the overview appends its
    /// deep-telemetry strip only when there is room).
    @ViewBuilder
    private func tierContent(
        tierId: String,
        height: CGFloat,
        metrics: HardwareVitalsInfo,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        switch tierId {
        case "compact":
            ultraCompactDashboard(
                metrics: metrics,
                cpuColor: cpuColor,
                gpuColor: gpuColor,
                ramColor: ramColor,
                powerColor: powerColor,
                netColor: netColor
            )
        case "immersive":
            tabbedDashboard(
                metrics: metrics,
                height: height,
                cpuColor: cpuColor,
                gpuColor: gpuColor,
                ramColor: ramColor,
                diskColor: diskColor,
                powerColor: powerColor,
                netColor: netColor
            )
        default:
            tabbedDashboard(
                metrics: metrics,
                height: height,
                cpuColor: cpuColor,
                gpuColor: gpuColor,
                ramColor: ramColor,
                diskColor: diskColor,
                powerColor: powerColor,
                netColor: netColor
            )
        }
    }

    @ViewBuilder
    private func tabbedDashboard(
        metrics: HardwareVitalsInfo,
        height: CGFloat,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        // The tabs are sized by the body they actually get, not by the tier's
        // estimate: a card that is co-planar with its pod can be shorter than
        // the drawer content it was asked to draw. Measuring here is what
        // keeps "no band leaves a void" true at every pod height.
        GeometryReader { proxy in
            // The four dashboard tabs live in the card header now, so the
            // body starts with content.
            PurahScrollableBody {
                VStack(alignment: .leading, spacing: 6) {
                    switch state.dashboardTab {
                    case .overview:
                        overviewTabContent(
                            metrics: metrics,
                            availableHeight: proxy.size.height,
                            cpuColor: cpuColor,
                            gpuColor: gpuColor,
                            ramColor: ramColor,
                            diskColor: diskColor,
                            powerColor: powerColor,
                            netColor: netColor
                        )
                    case .compute:
                        computeTabContent(
                            metrics: metrics,
                            availableHeight: proxy.size.height,
                            cpuColor: cpuColor,
                            gpuColor: gpuColor,
                            ramColor: ramColor,
                            diskColor: diskColor,
                            powerColor: powerColor,
                            netColor: netColor
                        )
                    case .io:
                        ioTabContent(
                            metrics: metrics,
                            availableHeight: proxy.size.height,
                            cpuColor: cpuColor,
                            ramColor: ramColor,
                            diskColor: diskColor,
                            powerColor: powerColor,
                            netColor: netColor
                        )
                    case .power:
                        powerTabContent(
                            metrics: metrics,
                            availableHeight: proxy.size.height,
                            cpuColor: cpuColor,
                            ramColor: ramColor,
                            diskColor: diskColor,
                            powerColor: powerColor,
                            netColor: netColor
                        )
                    case .processes:
                        processesTabContent(
                            metrics: metrics,
                            availableHeight: max(proxy.size.height - 12, 0)
                        )
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
        }
    }

    // MARK: - Tier 1: Ultra-Compact Dashboard (< 108pt)
    @ViewBuilder
    private func ultraCompactDashboard(
        metrics: HardwareVitalsInfo,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                miniStatusPill(
                    title: "CPU",
                    icon: "cpu",
                    value: "\(Int(metrics.cpuUsage * 100))%",
                    ratio: metrics.cpuUsage,
                    color: cpuColor,
                    detail: "Ld \(String(format: "%.1f", metrics.loadAverage1m))"
                )
                miniStatusPill(
                    title: "GPU",
                    icon: "display",
                    value: "\(Int(metrics.gpuUsage * 100))%",
                    ratio: metrics.gpuUsage,
                    color: gpuColor,
                    detail: metrics.thermalStateLabel
                )
            }
            HStack(spacing: 4) {
                miniStatusPill(
                    title: "RAM",
                    icon: "memorychip",
                    value: "\(Int(metrics.memoryUsage * 100))%",
                    ratio: metrics.memoryUsage,
                    color: ramColor,
                    detail: "\(String(format: "%.1f", metrics.memoryUsedGB))G"
                )
                if metrics.batteryIsPresent {
                    miniStatusPill(
                        title: "NET/BAT",
                        icon: batteryIcon(level: metrics.batteryLevel, isCharging: metrics.isCharging),
                        value: "\(metrics.batteryLevel)%",
                        ratio: Double(metrics.batteryLevel) / 100.0,
                        color: powerColor,
                        detail: formatSpeed(metrics.networkDownSpeed)
                    )
                } else {
                    let netRatio = min((metrics.networkDownSpeed + metrics.networkUpSpeed) / 10_485_760.0, 1.0)
                    miniStatusPill(
                        title: "NET",
                        icon: "network",
                        value: formatSpeed(metrics.networkDownSpeed),
                        ratio: netRatio,
                        color: netColor,
                        detail: metrics.powerSystemWatts > 0 ? formatWatts(metrics.powerSystemWatts) : metrics.powerSource
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func miniStatusPill(
        title: String,
        icon: String,
        value: String,
        ratio: Double,
        color: Color,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 7.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                Text(title)
                    .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                Text(value)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(color)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(tokens.hudPrimaryInk.opacity(0.08))
                    Capsule()
                        .fill(color)
                        .frame(width: max(geo.size.width * CGFloat(min(max(ratio, 0.0), 1.0)), 2))
                }
            }
            .frame(height: 3)

            Text(detail)
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
                .lineLimit(1)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3.5)
        .background(tokens.hudPrimaryInk.opacity(0.035))
        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius)).stroke(palette.borderColor.opacity(0.16), lineWidth: 0.6))
    }

    // MARK: - Tab: Overview
    @ViewBuilder
    private func overviewTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        overviewSheet(
            metrics: metrics,
            availableHeight: availableHeight,
            cpuColor: cpuColor,
            gpuColor: gpuColor,
            ramColor: ramColor,
            diskColor: diskColor,
            powerColor: powerColor,
            netColor: netColor
        )
    }

    // MARK: - Overview Sheet (bento)

    /// A bento of instrument tiles rather than one surface divided by
    /// hairlines. The card is still the only elevation; each tile is a 3–4%
    /// fill plus its metric's identity hue in one corner, which is what gives
    /// six unrelated readings a boundary without drawing six coloured boxes.
    /// The process list below stays full-bleed — it is a table, not an
    /// instrument, and boxing its rows would turn a glance into a hunt.
    private func overviewSheet(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        // The instruments keep their natural size: the two cell rows, the
        // network band and the machine-facts grid never stretch with the
        // drawer. Everything outside that zone is a process list, so a tall
        // drawer shows more processes instead of taller charts.
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: Self.overviewContentNaturalHeight
        )
        let cpuBuckets = columnBuckets(.cpu, scope: .realTime30s, maximumColumns: 30)
        let gpuBuckets = columnBuckets(.gpu, scope: .realTime30s, maximumColumns: 30)
        let ramBuckets = columnBuckets(.ram, scope: .realTime30s, maximumColumns: 30)
        let batteryBuckets = columnBuckets(.power, scope: .hours12, maximumColumns: 30)
        let batteryStates = VitalsStateHistory.stateValues(
            for: batteryBuckets,
            points: batteryStatePointsForDisplay
        )
        let batteryColors = batteryStates.map {
            VitalsStateRibbon.color(for: $0 ?? 0, tokens: tokens)
        }

        let instruments = VStack(spacing: Self.vitalsTileGap) {
            HStack(spacing: Self.vitalsTileGap) {
                vitalsTile(tint: cpuColor) {
                    overviewCell(
                        title: "CPU",
                        value: "\(Int(metrics.cpuUsage * 100))%",
                        tint: cpuColor,
                        detail: "Usr \(Int(metrics.cpuUserUsage * 100))% · Sys \(Int(metrics.cpuSystemUsage * 100))% · Load \(String(format: "%.1f", metrics.loadAverage1m))",
                        hoverMetric: .cpu,
                        plot: AnyView(overviewColumnPlot(metric: .cpu, buckets: cpuBuckets)),
                        spokenLabel: String(
                            format: "vitals.a11y.metric".localized,
                            "CPU",
                            Int(metrics.cpuUsage * 100)
                        ),
                        onDrillDown: { drillDown(to: .compute) }
                    )
                }

                vitalsTile(tint: gpuColor) {
                    overviewCell(
                        title: "GPU",
                        value: "\(Int(metrics.gpuUsage * 100))%",
                        tint: gpuColor,
                        detail: "\(metrics.chipModelName) · \(metrics.thermalStateLabel)",
                        hoverMetric: .gpu,
                        plot: AnyView(overviewColumnPlot(metric: .gpu, buckets: gpuBuckets)),
                        spokenLabel: String(
                            format: "vitals.a11y.metric".localized,
                            "GPU",
                            Int(metrics.gpuUsage * 100)
                        ),
                        onDrillDown: { drillDown(to: .compute) }
                    )
                }
            }
            .frame(height: Self.overviewCellNaturalHeight)

            HStack(spacing: Self.vitalsTileGap) {
                vitalsTile(tint: ramColor) {
                    overviewCell(
                        title: "RAM",
                        value: "\(Int(metrics.memoryUsage * 100))%",
                        tint: ramColor,
                        detail: ramDetail(metrics),
                        hoverMetric: .ram,
                        plot: AnyView(overviewColumnPlot(metric: .ram, buckets: ramBuckets)),
                        spokenLabel: String(
                            format: "vitals.a11y.metric".localized,
                            "RAM",
                            Int(metrics.memoryUsage * 100)
                        ),
                        onDrillDown: { drillDown(to: .compute) }
                    )
                }

                vitalsTile(tint: powerColor) {
                    if metrics.batteryIsPresent {
                        overviewCell(
                            title: "BATTERY",
                            value: "\(metrics.batteryLevel)%",
                            tint: powerColor,
                            detail: "Health \(metrics.batteryHealthPercent)% · \(metrics.batteryCycleCount) cyc · \(metrics.isCharging ? "Charging" : metrics.powerSource)",
                            hoverMetric: .power,
                            plot: AnyView(
                                overviewColumnPlot(
                                    metric: .power,
                                    buckets: batteryBuckets,
                                    bucketColors: batteryColors
                                )
                            ),
                            spokenLabel: String(
                                format: "vitals.a11y.metric".localized,
                                "BATTERY",
                                metrics.batteryLevel
                            ),
                            onDrillDown: { drillDown(to: .power) }
                        )
                    } else {
                        let powerValue = metrics.powerSystemWatts > 0
                            ? formatWatts(metrics.powerSystemWatts)
                            : localizedThermalState(metrics.thermalStateLabel)
                        let powerDetail = "\(metrics.powerSource) · \(localizedThermalState(metrics.thermalStateLabel))"
                        overviewCell(
                            title: "POWER",
                            value: powerValue,
                            tint: powerColor,
                            detail: powerDetail,
                            hoverMetric: .power,
                            plot: AnyView(
                                overviewColumnPlot(
                                    metric: .power,
                                    buckets: batteryBuckets
                                )
                            ),
                            spokenLabel: "POWER, \(powerValue)",
                            onDrillDown: { drillDown(to: .power) }
                        )
                    }
                }
            }
            .frame(height: Self.overviewCellNaturalHeight)

            vitalsTile(tint: netColor) {
                overviewNetworkBand(metrics: metrics)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        drillDown(to: .io)
                    }
            }
            .frame(height: Self.overviewNetworkNaturalHeight)

            vitalsTile(tint: nil) {
                overviewSystemInfoRow(metrics: metrics)
            }
            .frame(height: Self.overviewSystemInfoHeight, alignment: .topLeading)
        }
        .frame(height: split.content, alignment: .top)

        return VStack(spacing: 0) {
            instruments
            if split.list >= Self.processListMinimumHeight {
                processListSection(
                    metrics: metrics,
                    height: split.list,
                    metric: .cpu
                )
            }
        }
    }

    private static let overviewCellNaturalHeight: CGFloat = 62
    private static let overviewNetworkNaturalHeight: CGFloat = 54
    private static let overviewSystemInfoHeight: CGFloat = 80
    /// The gap between bento tiles. The drawer card is 12pt, so 6pt of gap and
    /// an 8pt tile radius keep the nested corners concentric.
    static let vitalsTileGap: CGFloat = 6
    /// The page-wide time-window control above the instruments.
    static let scopeControlHeight: CGFloat = 18
    /// The two cell rows, the network band, the machine-facts grid and the
    /// three gaps between them: what the tab draws before the process list
    /// starts.
    static let overviewContentNaturalHeight: CGFloat =
        overviewCellNaturalHeight * 2
        + overviewNetworkNaturalHeight
        + overviewSystemInfoHeight
        + vitalsTileGap * 3
    /// A list header plus at least one row; below this, the drawer is simply
    /// too short to show a process list and the instruments own the height.
    static let processListMinimumHeight: CGFloat =
        VitalsProcessListBudget.headerHeight
        + VitalsProcessListBudget.rowPitch
        + 12

    private func drillDown(to tab: VitalsDashboardTab) {
        withAnimation(PurahMotionPolicy.tabSwitch) {
            state.dashboardTab = tab
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    func overviewCell(
        title: String,
        value: String,
        tint: Color,
        detail: String,
        hoverMetric: VitalsMetricType? = nil,
        plot: AnyView,
        spokenLabel: String,
        onDrillDown: (() -> Void)? = nil
    ) -> some View {
        let hoveredBucket: VitalsBucket? = {
            guard let hoverMetric,
                  let overviewHover,
                  overviewHover.metric == hoverMetric,
                  overviewHover.buckets.indices.contains(overviewHover.index) else {
                return nil
            }
            return overviewHover.buckets[overviewHover.index]
        }()
        let displayedValue = hoveredBucket.map {
            "\(Int(($0.mean * 100).rounded()))%"
        } ?? value
        let displayedDetail = hoveredBucket.map {
            "\(VitalsColumnFormatting.minuteTime($0.start)) · \(Int(($0.mean * 100).rounded()))%"
        } ?? detail

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(displayedValue)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            plot
            .frame(maxHeight: .infinity)
            .frame(minHeight: 20)

            Text(displayedDetail)
                .font(.system(size: 7.5, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture {
            onDrillDown?()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenLabel)
    }

    /// The Overview cell reads on a fixed 0…1 scale, so a 1% idle reading
    /// stays a 1% column instead of zooming its own noise across the plot.
    private func overviewColumnPlot(
        metric: VitalsMetricType,
        buckets: [VitalsBucket],
        bucketColors: [Color]? = nil
    ) -> some View {
        let displayedBuckets = overviewHover?.metric == metric
            ? overviewHover?.buckets ?? buckets
            : buckets
        let displayedColors = overviewHover?.metric == metric
            ? overviewHover?.bucketColors
            : bucketColors
        return VitalsColumnStrip(
            buckets: displayedBuckets,
            domain: .percentage,
            tint: VitalsColorResolver.identityColor(for: metric),
            bucketColors: displayedColors,
            metric: metric,
            thresholds: effectiveThresholds,
            hoveredIndex: Binding(
                get: {
                    guard let overviewHover, overviewHover.metric == metric else { return nil }
                    return overviewHover.index
                },
                set: { newValue in
                    if let newValue {
                        let snapshot = overviewHover?.metric == metric
                            ? overviewHover?.buckets ?? buckets
                            : buckets
                        let snapshotColors = overviewHover?.metric == metric
                            ? overviewHover?.bucketColors
                            : bucketColors
                        overviewHover = VitalsOverviewHover(
                            metric: metric,
                            index: newValue,
                            buckets: snapshot,
                            bucketColors: snapshotColors
                        )
                    } else if overviewHover?.metric == metric {
                        overviewHover = nil
                    }
                }
            )
        )
    }

    private func ramDetail(_ metrics: HardwareVitalsInfo) -> String {
        "\(compactGB(metrics.memoryUsedGB)) / \(compactGB(metrics.memoryTotalGB)) G · Wired \(compactGB(metrics.memoryWiredGB)) · Swp \(compactSwap(metrics.memorySwapUsedMB))"
    }

    /// Whole gigabytes lose their `.0`; the cell row has one line and the
    /// total already carries the unit, so the fractions only earn their space
    /// when they are real.
    private func compactGB(_ value: Double) -> String {
        VitalsTelemetryFormatter.compactGB(value)
    }

    private func compactSwap(_ megabytes: Double) -> String {
        VitalsTelemetryFormatter.compactSwap(megabytes)
    }

    /// A machine without swap has no total worth showing, so the footer drops
    /// the "/ total" half instead of claiming "0 / 0 GB".
    private func ramFooter(
        _ metrics: HardwareVitalsInfo,
        usedGB: Double,
        totalGB: Double
    ) -> String {
        if totalGB > 0 {
            return String(
                format: "vitals.compute.ramFooter".localized,
                compactGB(usedGB),
                compactGB(totalGB),
                localizedMemoryPressure(metrics.memoryPressureLevel)
            )
        }
        return String(
            format: "vitals.compute.ramFooterNoSwap".localized,
            compactGB(usedGB),
            localizedMemoryPressure(metrics.memoryPressureLevel)
        )
    }

    /// The storage pressure level is a stable English token; the footer shows
    /// the same state in the reader's language.
    private func localizedMemoryPressure(_ level: String) -> String {
        switch level.lowercased() {
        case "normal": return "vitals.pressureState.normal".localized
        case "warning": return "vitals.pressureState.warning".localized
        case "critical": return "vitals.pressureState.critical".localized
        default: return level
        }
    }

    /// `thermalStateLabel` is the service's stable English token; the legend
    /// renders the same state in the reader's language.
    private func localizedThermalState(_ label: String) -> String {
        switch label.lowercased() {
        case "nominal": return "vitals.thermal.nominal".localized
        case "fair": return "vitals.thermal.fair".localized
        case "serious": return "vitals.thermal.serious".localized
        case "critical": return "vitals.thermal.critical".localized
        default: return label
        }
    }

    private func overviewNetworkBand(
        metrics: HardwareVitalsInfo
    ) -> some View {
        let downBuckets = columnBuckets(.network, scope: .realTime30s)
        let upBuckets = columnBuckets(.networkUp, scope: .realTime30s)
        let domain = throughputDomain([downBuckets, upBuckets])
        let downTint = VitalsColorResolver.identityColor(for: .network)
        let upTint = tokens.primaryAccent

        return VStack(spacing: 5) {
            overviewNetworkRow(
                label: "NET ↓",
                speed: metrics.networkDownSpeed,
                tint: downTint,
                buckets: downBuckets,
                domain: domain,
                total: metrics.networkTotalReceivedGB,
                spokenLabel: String(
                    format: "vitals.a11y.networkDown".localized,
                    spokenSpeed(metrics.networkDownSpeed)
                )
            )
            overviewNetworkRow(
                label: "NET ↑",
                speed: metrics.networkUpSpeed,
                tint: upTint,
                buckets: upBuckets,
                domain: domain,
                total: metrics.networkTotalSentGB,
                spokenLabel: String(
                    format: "vitals.a11y.networkUp".localized,
                    spokenSpeed(metrics.networkUpSpeed)
                )
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxHeight: .infinity)
    }

    private func overviewNetworkRow(
        label: String,
        speed: Double,
        tint: Color,
        buckets: [VitalsBucket],
        domain: VitalsColumnDomain,
        total: Double,
        spokenLabel: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
            Text(formatSpeed(speed))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(tint)
                .lineLimit(1)
                .fixedSize()
            VitalsColumnStrip(
                buckets: buckets,
                domain: domain,
                tint: tint,
                metric: .network,
                thresholds: effectiveThresholds,
                hoveredIndex: .constant(nil),
                showsHover: false
            )
            .frame(maxWidth: .infinity)
            Text(String(format: "Σ %.1f G", total))
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
                .frame(width: 62, alignment: .trailing)
        }
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private func spokenSpeed(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576.0 {
            return String(
                format: "vitals.a11y.megabytesPerSecond".localized,
                String(format: "%.1f", bytesPerSec / 1_048_576.0)
            )
        }
        if bytesPerSec >= 1024.0 {
            return String(
                format: "vitals.a11y.kilobytesPerSecond".localized,
                String(format: "%.0f", bytesPerSec / 1024.0)
            )
        }
        return String(
            format: "vitals.a11y.bytesPerSecond".localized,
            String(format: "%.0f", bytesPerSec)
        )
    }

    /// Three rows of machine facts in the same label/value grammar as the
    /// breakdown row below: identity, capacity and thermals. They sit in the
    /// fixed instrument zone; the process list below is what grows.
    private func overviewSystemInfoRow(metrics: HardwareVitalsInfo) -> some View {
        let cores = metrics.performanceCoreCount + metrics.efficiencyCoreCount
        let os = "macOS " + ProcessInfo.processInfo.operatingSystemVersion.macOSName
        let uptime = String(
            format: "vitals.overview.uptime".localized,
            uptimeLabel(metrics.systemUptimeSeconds)
        )
        let load = String(
            format: "vitals.overview.load".localized,
            metrics.loadAverage1m,
            metrics.loadAverage5m,
            metrics.loadAverage15m
        )
        let fanLabel = "vitals.thermal.fan".localized
        let fan = metrics.fanRPM.map { "\(fanLabel) \($0) RPM" }
            ?? "vitals.thermal.fanless".localized
        let fanIcon = metrics.fanRPM == nil ? "fanblades.slash" : "fanblades"

        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow {
                    systemFact(icon: "cpu", value: metrics.chipModelName)
                    systemFact(
                        icon: "memorychip",
                        value: cores > 0
                            ? String(format: "vitals.overview.cores".localized, cores)
                            : "—"
                    )
                    systemFact(icon: "desktopcomputer", value: os)
                }
                GridRow {
                    systemFact(
                        icon: "memorychip",
                        value: "\(compactGB(metrics.memoryTotalGB)) GB RAM"
                    )
                    systemFact(
                        icon: "internaldrive",
                        value: "\(compactGB(metrics.diskTotalGB)) GB SSD"
                    )
                    systemFact(icon: "clock", value: uptime)
                }
                GridRow {
                    systemFact(icon: "speedometer", value: load)
                    systemFact(icon: fanIcon, value: fan)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func systemFact(icon: String, value: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9))
                .foregroundColor(tokens.hudSecondaryInk)
            Text(value)
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func uptimeLabel(_ seconds: Double) -> String {
        let total = Int(max(seconds, 0))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    // MARK: - Bento Instrument Tiles

    /// One instrument tile inside the drawer card. The card itself is 12pt, so
    /// the inner radius is 8pt and tiles sit 6pt apart — nested corners read as
    /// one drawing only when the inner radius shrinks by the gap.
    ///
    /// Fill and stroke are decoration: no shadow (Purah's only elevation
    /// language is the alert glow), no hit region, and the identity hue stays a
    /// corner wash at ≤14% so a threshold alarm's own colour still reads as ink
    /// rather than as a tinted background.
    func vitalsTile<Content: View>(
        tint: Color?,
        clipsContent: Bool = true,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let radius = CGFloat(tokens.geometry.cardRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let spec = tokens.surfaceSpec
        let isDark = tokens.isDark
        let wash = isDark ? 0.14 : 0.08
        let stroke = isDark ? 0.16 : 0.12
        let neutralFill = isDark ? 0.035 : 0.03
        let tileFill = spec.hudPillElevated ? tokens.hudPrimaryInk.opacity(neutralFill) : tokens.cardFill
        let hasBorderPass = spec.cardStrokes.contains { $0.colorRole == .border }
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .elevatedCard)

        let bodyContent = content()
            // Fill the frame the call site set, so the tile's fill and stroke
            // cover the whole slot rather than only the content's natural
            // height. Every call site gives the tile an explicit height.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

        return Group {
            if clipsContent {
                bodyContent.clipShape(shape)
            } else {
                bodyContent
            }
        }
            .background {
                ZStack {
                    PurahSeatedShadowStackBackground(
                        shape: shape,
                        baseFill: tileFill,
                        shadows: spec.cardOuterShadows,
                        tokens: tokens,
                        accent: tint
                    )
                    if let tint {
                        shape.fill(
                            LinearGradient(
                                colors: [tint.opacity(wash), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                    if !replacesAll {
                        PurahTopLightSheenOverlay(
                            strength: spec.topLightSheenStrength * 0.55,
                            isDark: isDark,
                            backdropMode: spec.backdropMode,
                            crispness: spec.sheenSpecularCrispness
                        )
                        .clipShape(shape)
                    }
                    PurahSurfaceCustomChromeLayer(
                        tokens: tokens,
                        slot: .elevatedCard,
                        placement: .underlay,
                        cornerRadius: radius,
                        accentColor: tint,
                        surfaceFillHex: tokens.variant.cardFillHex
                    )
                    .clipShape(shape)

                    // Draw tile borders and inner shadows inside `.background`
                    // rather than `.overlay` so unclipped inline dropdowns
                    // (`clipsContent: false`) rise cleanly above the tile
                    // frame without a 1pt stroke bleeding across the open menu.
                    if !replacesAll {
                        PurahInnerShadowStackOverlay(
                            shape: shape,
                            shadows: spec.cardInnerShadows,
                            tokens: tokens,
                            accent: tint
                        )
                    }

                    PurahStrokeStackOverlay(
                        shape: shape,
                        strokes: spec.cardStrokes,
                        slot: .elevatedCard,
                        tokens: tokens,
                        accent: tint,
                        borderColorOverride: tint?.opacity(stroke)
                    )

                    if let tint, !hasBorderPass,
                       !PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: .elevatedCard) {
                        shape.strokeBorder(tint.opacity(stroke), lineWidth: 0.75)
                    }

                    PurahSurfaceCustomChromeLayer(
                        tokens: tokens,
                        slot: .elevatedCard,
                        placement: .overlay,
                        cornerRadius: radius,
                        accentColor: tint,
                        surfaceFillHex: tokens.variant.cardFillHex
                    )
                    .clipShape(shape)
                }
                .allowsHitTesting(false)
            }
    }

    // MARK: - Tab: Compute (CPU, GPU & RAM)
    @ViewBuilder
    private func computeTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        gpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        let cpuDetail: String = {
            let cores = metrics.performanceCoreCount + metrics.efficiencyCoreCount
            guard cores > 0 else { return metrics.chipModelName }
            return String(
                format: "vitals.compute.cpuDetail".localized,
                metrics.chipModelName,
                metrics.performanceCoreCount,
                metrics.efficiencyCoreCount
            )
        }()
        let gpuDetail = metrics.gpuCoreCount > 0
            ? String(format: "vitals.compute.gpuDetail".localized, metrics.chipModelName, metrics.gpuCoreCount)
            : metrics.chipModelName
        let gpuMemory = metrics.gpuMemoryInUseMB >= 1024
            ? String(format: "%.1f G", metrics.gpuMemoryInUseMB / 1024.0)
            : String(format: "%.0f M", metrics.gpuMemoryInUseMB)
        let swapUsedGB = metrics.memorySwapUsedMB / 1024.0
        let swapTotalGB = metrics.memorySwapTotalMB / 1024.0
        let scope = state.scope(for: .compute)
        let cpuBuckets = columnBuckets(.cpu, scope: scope)
        let gpuBuckets = columnBuckets(.gpu, scope: scope)
        // The three bands draw at their natural height; the drawer's surplus
        // belongs to the process list below them.
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: Self.computeContentNaturalHeight
        )

        let instruments = VStack(spacing: Self.vitalsTileGap) {
            vitalsScopeRow(
                for: .compute,
                tint: VitalsColorResolver.cpuIdentity.adaptiveInk(for: colorScheme)
            )

            vitalsTile(tint: cpuColor, clipsContent: false) {
                VitalsMetricColumnBand(
                    metric: .cpu,
                    title: "CPU",
                    detail: detailWithRange(cpuDetail, metric: .cpu, scope: scope),
                    rangeLabel: VitalsColumnFormatting.duration(scope.durationSeconds),
                    liveValue: "\(Int(metrics.cpuUsage * 100))%",
                    tint: cpuColor,
                    columnTint: VitalsColorResolver.identityColor(for: .cpu),
                    buckets: cpuBuckets,
                    domain: .percentage,
                    scope: scope,
                    thresholds: effectiveThresholds,
                    nowLabel: "vitals.range.now".localized,
                    liveFooter: nil,
                    rangeFooter: rangeFooter(.cpu, scope: scope),
                    valueFormatter: { "\(Int(($0 * 100).rounded()))%" },
                    plotMinHeight: 20,
                    plotMaxHeight: nil,
                    extra: AnyView(
                        VStack(alignment: .leading, spacing: 5) {
                            vitalsCoreGrid(
                                usages: metrics.cpuCoreUsages,
                                performanceCount: metrics.performanceCoreCount,
                                efficiencyCount: metrics.efficiencyCoreCount,
                                tint: cpuColor
                            )
                            .padding(.top, 1)
                            temperatureHistoryStrip(
                                title: "CPU \(String("vitals.power.temp".localized))",
                                current: metrics.cpuTemperatureCelsius,
                                history: vitals.cpuTemperatureHistory,
                                grid: cpuBuckets,
                                tint: cpuColor,
                                metric: .cpu
                            )
                            vitalsLegend([
                                ("USR", "\(Int(metrics.cpuUserUsage * 100))", cpuColor),
                                ("SYS", "\(Int(metrics.cpuSystemUsage * 100))", VitalsColorResolver.warningYellow),
                                ("IDLE", "\(Int(metrics.cpuIdleUsage * 100))", tokens.hudPrimaryInk.opacity(0.35)),
                                (
                                    "vitals.compute.thermal".localized,
                                    localizedThermalState(metrics.thermalStateLabel),
                                    tokens.hudPrimaryInk.opacity(0.8)
                                )
                            ])
                        }
                    ),
                    onCycle: { cycleScope(for: .compute) },
                    collapsesWhenEmpty: true,
                    showsFooter: false,
                    headerAccessory: metrics.fanCount > 0
                        ? AnyView(fanControlDropdownPill(metrics: metrics, cpuColor: cpuColor))
                        : nil,
                    valueReservedWidth: 48,
                    previewHoveredIndex: columnHoverPreviews[.cpu]
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.cpuBandNaturalHeight, alignment: .topLeading)
            }
            .zIndex(10)

            vitalsTile(tint: gpuColor) {
                VitalsMetricColumnBand(
                    metric: .gpu,
                    title: "GPU",
                    detail: detailWithRange(gpuDetail, metric: .gpu, scope: scope),
                    rangeLabel: VitalsColumnFormatting.duration(scope.durationSeconds),
                    liveValue: "\(Int(metrics.gpuUsage * 100))%",
                    tint: gpuColor,
                    columnTint: VitalsColorResolver.identityColor(for: .gpu),
                    buckets: gpuBuckets,
                    domain: .percentage,
                    scope: scope,
                    thresholds: effectiveThresholds,
                    nowLabel: "vitals.range.now".localized,
                    liveFooter: nil,
                    rangeFooter: rangeFooter(.gpu, scope: scope),
                    valueFormatter: { "\(Int(($0 * 100).rounded()))%" },
                    plotMinHeight: 30,
                    plotMaxHeight: nil,
                    extra: AnyView(
                        VStack(alignment: .leading, spacing: 5) {
                            temperatureHistoryStrip(
                                title: "GPU \(String("vitals.power.temp".localized))",
                                current: metrics.gpuTemperatureCelsius,
                                history: vitals.gpuTemperatureHistory,
                                grid: gpuBuckets,
                                tint: gpuColor,
                                metric: .gpu
                            )
                            vitalsLegend([
                                ("RENDERER", "\(Int(metrics.gpuRendererUsage * 100))", gpuColor),
                                ("TILER", "\(Int(metrics.gpuTilerUsage * 100))", tokens.hudPrimaryInk.opacity(0.45)),
                                ("MEM", gpuMemory, tokens.hudPrimaryInk.opacity(0.8))
                            ])
                        }
                    ),
                    onCycle: { cycleScope(for: .compute) },
                    valueReservedWidth: 48,
                    previewHoveredIndex: columnHoverPreviews[.gpu]
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.gpuBandNaturalHeight, alignment: .topLeading)
            }

            vitalsTile(tint: ramColor) {
                VitalsMetricColumnBand(
                    metric: .ram,
                    title: "RAM",
                    detail: detailWithRange(
                        String(
                            format: "vitals.compute.ramDetail".localized,
                            compactGB(metrics.memoryTotalGB)
                        ),
                        metric: .ram,
                        scope: scope
                    ),
                    rangeLabel: VitalsColumnFormatting.duration(scope.durationSeconds),
                    liveValue: "\(Int(metrics.memoryUsage * 100))%",
                    tint: ramColor,
                    columnTint: VitalsColorResolver.identityColor(for: .ram),
                    buckets: columnBuckets(.ram, scope: scope),
                    domain: .percentage,
                    scope: scope,
                    thresholds: effectiveThresholds,
                    nowLabel: "vitals.range.now".localized,
                    liveFooter: ramFooter(metrics, usedGB: swapUsedGB, totalGB: swapTotalGB),
                    rangeFooter: rangeFooter(.ram, scope: scope),
                    valueFormatter: { "\(Int(($0 * 100).rounded()))%" },
                    plotMinHeight: 32,
                    plotMaxHeight: nil,
                    extra: AnyView(
                        VStack(alignment: .leading, spacing: 5) {
                            vitalsCompositionBar(segments: [
                                (metrics.memoryActiveGB, ramColor.opacity(0.9)),
                                (metrics.memoryWiredGB, tokens.hudPrimaryInk.opacity(0.42)),
                                (metrics.memoryCompressedGB, VitalsColorResolver.warningYellow.opacity(0.85)),
                                (metrics.memoryCachedGB, tokens.hudPrimaryInk.opacity(0.20)),
                                (metrics.memoryFreeGB, tokens.hudPrimaryInk.opacity(0.08))
                            ])
                            vitalsLegend([
                                ("ACTIVE", compactGB(metrics.memoryActiveGB), ramColor),
                                ("WIRED", compactGB(metrics.memoryWiredGB), tokens.hudPrimaryInk.opacity(0.55)),
                                ("COMPR", compactGB(metrics.memoryCompressedGB), VitalsColorResolver.warningYellow),
                                ("CACHED", compactGB(metrics.memoryCachedGB), tokens.hudPrimaryInk.opacity(0.30)),
                                ("FREE", compactGB(metrics.memoryFreeGB), tokens.hudPrimaryInk.opacity(0.16))
                            ])
                        }
                    ),
                    onCycle: { cycleScope(for: .compute) },
                    valueReservedWidth: 48,
                    previewHoveredIndex: columnHoverPreviews[.ram]
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.ramBandNaturalHeight, alignment: .topLeading)
            }
        }
        .frame(height: split.content, alignment: .top)

        VStack(spacing: 0) {
            instruments
            if split.list >= Self.processListMinimumHeight {
                processListSection(
                    metrics: metrics,
                    height: split.list,
                    metric: .cpu
                )
            }
        }
    }

    /// Natural heights of the three Compute bands at rest: header, plot and
    /// the band's own extra (the CPU core grid, the GPU/RAM legends) plus the
    /// 12pt of vertical padding. They are inputs to the budget, not floors.
    private static let cpuBandNaturalHeight: CGFloat = 180
    private static let gpuBandNaturalHeight: CGFloat = 127
    private static let ramBandNaturalHeight: CGFloat = 115
    /// The range control, three bands and the three gaps between them.
    private static let computeContentNaturalHeight: CGFloat =
        scopeControlHeight
        + cpuBandNaturalHeight
        + gpuBandNaturalHeight
        + ramBandNaturalHeight
        + vitalsTileGap * 3

    /// A temperature history under a metric band: it borrows the band's own
    /// buckets, so every column is exactly as wide as the plot above it.
    private func temperatureHistoryStrip(
        title: String,
        current: Double?,
        history: [VitalsHistoryPoint],
        grid: [VitalsBucket],
        tint: Color,
        metric: VitalsMetricType
    ) -> some View {
        let readings = VitalsHistoryBuffer.means(for: grid, points: history)
        let buckets = zip(grid, readings).map { slot, reading in
            let ratio = min(max((reading - 30.0) / 70.0, 0.03), 1.0)
            return VitalsBucket(start: slot.start, end: slot.end, mean: ratio)
        }
        let colors = readings.map { thermalTint($0, fallback: tint) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text(temperatureText(current))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(thermalTint(current, fallback: tint))
                    .lineLimit(1)
            }
            VitalsColumnStrip(
                buckets: buckets,
                domain: .percentage,
                tint: tint,
                bucketColors: colors,
                metric: metric,
                thresholds: effectiveThresholds,
                hoveredIndex: .constant(nil),
                showsHover: false
            )
            .frame(height: 20)
        }
    }

    private func temperatureText(_ value: Double?) -> String {
        guard let value, value > 0 else { return "—" }
        return "\(Int(value.rounded()))°C"
    }

    private func thermalTint(_ value: Double?, fallback: Color) -> Color {
        guard let value, value > 0 else { return tokens.hudSecondaryInk }
        if value >= 80 { return palette.dangerAccent }
        if value >= 65 { return VitalsColorResolver.warningYellow }
        return fallback
    }

    // MARK: - Per-Core Heat Grid

    @ViewBuilder
    private func vitalsCoreGrid(
        usages: [Double],
        performanceCount: Int,
        efficiencyCount: Int,
        tint: Color
    ) -> some View {
        let splitKnown = performanceCount > 0
            && efficiencyCount > 0
            && usages.count == performanceCount + efficiencyCount
        let performanceUsages = splitKnown
            ? Array(usages.prefix(performanceCount))
            : usages
        let efficiencyUsages = splitKnown
            ? Array(usages.dropFirst(performanceCount))
            : []

        GeometryReader { geo in
            if let layout = VitalsCoreGridMetrics.resolve(
                availableWidth: geo.size.width,
                performanceCount: performanceUsages.count,
                efficiencyCount: efficiencyUsages.count
            ) {
                HStack(alignment: .top, spacing: VitalsCoreGridMetrics.groupGap) {
                    vitalsCoreGroup(
                        usages: performanceUsages,
                        alpha: 0.95,
                        blockWidth: layout.performanceWidth,
                        startIndex: 1,
                        kind: splitKnown ? .performance : nil,
                        tint: tint
                    )
                    if !efficiencyUsages.isEmpty {
                        vitalsCoreGroup(
                            usages: efficiencyUsages,
                            alpha: 0.55,
                            blockWidth: layout.efficiencyWidth,
                            startIndex: performanceUsages.count + 1,
                            kind: .efficiency,
                            tint: tint
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 62)
    }

    private enum CoreKind {
        case performance
        case efficiency
    }

    @ViewBuilder
    private func vitalsCoreGroup(
        usages: [Double],
        alpha: Double,
        blockWidth: CGFloat,
        startIndex: Int,
        kind: CoreKind?,
        tint: Color
    ) -> some View {
        VStack(spacing: 2.5) {
            HStack(alignment: .bottom, spacing: VitalsCoreGridMetrics.intraGroupSpacing) {
                ForEach(Array(usages.enumerated()), id: \.offset) { offset, usage in
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(tokens.hudPrimaryInk.opacity(0.055))
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(tint.opacity(alpha))
                            .frame(height: max(50 * CGFloat(min(max(usage, 0), 1)), 2))
                    }
                    .frame(width: blockWidth, height: 40)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(coreAccessibilityLabel(
                        index: startIndex + offset,
                        usage: usage,
                        kind: kind
                    ))
                }
            }
            .frame(height: 50)

            HStack(spacing: VitalsCoreGridMetrics.intraGroupSpacing) {
                ForEach(Array(usages.enumerated()), id: \.offset) { _, usage in
                    if blockWidth >= 11 {
                        Text("\(Int(usage * 100))")
                            .font(.system(
                                size: blockWidth >= 17 ? 6.5 : 6,
                                weight: .semibold,
                                design: .monospaced
                            ))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .frame(width: blockWidth)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    } else {
                        Color.clear.frame(width: blockWidth, height: 8)
                    }
                }
            }
        }
    }

    private func coreAccessibilityLabel(index: Int, usage: Double, kind: CoreKind?) -> String {
        let percent = Int((min(max(usage, 0), 1) * 100).rounded())
        let key: String = switch kind {
        case .performance: "vitals.a11y.corePerformance"
        case .efficiency: "vitals.a11y.coreEfficiency"
        case nil: "vitals.a11y.core"
        }
        return String(format: key.localized, index, percent)
    }

    // MARK: - Tab: Net/Disk
    @ViewBuilder
    private func ioTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        let upColor = tokens.primaryAccent
        let writeColor = tokens.hudPrimaryInk.opacity(0.5)
        let usedGB = max(metrics.diskTotalGB - metrics.diskFreeGB, 0)
        let usedRatio = metrics.diskTotalGB > 0 ? usedGB / metrics.diskTotalGB : 0
        let scope = state.scope(for: .io)
        let downBuckets = columnBuckets(.network, scope: scope)
        let upBuckets = columnBuckets(.networkUp, scope: scope)
        let readBuckets = columnBuckets(.diskRead, scope: scope)
        let writeBuckets = columnBuckets(.diskWrite, scope: scope)
        // Both rows in a band share one log domain, so a quiet upload is not
        // stretched to the height of a busy download.
        let netDomain = throughputDomain([downBuckets, upBuckets])
        let diskDomain = throughputDomain([readBuckets, writeBuckets])
        let rateFormatter: (Double) -> String = { formatSpeed($0) }
        let externalVolumes = externalVolumeService.volumes
        let effectiveIONaturalHeight = Self.ioContentNaturalHeight
            + (externalVolumes.isEmpty ? 0 : Self.externalVolumeStripHeight + Self.vitalsTileGap)
        // The plots keep their natural height; surplus height goes to the
        // network process list below them.
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: effectiveIONaturalHeight
        )

        let instruments = VStack(spacing: Self.vitalsTileGap) {
            vitalsScopeRow(
                for: .io,
                tint: VitalsColorResolver.networkIdentity.adaptiveInk(for: colorScheme)
            )

            vitalsTile(tint: netColor) {
                VitalsThroughputBand(
                    metric: .network,
                    title: "NETWORK",
                    detail: detailWithRange(
                        "\(metrics.networkInterfaceName) · \(metrics.localIPAddress)",
                        metric: .network,
                        scope: scope
                    ),
                    headerValue: formatSpeed(
                        metrics.networkDownSpeed + metrics.networkUpSpeed
                    ),
                    tint: netColor,
                    rows: [
                        VitalsThroughputBandRow(
                            glyph: "↓",
                            liveValue: formatSpeed(metrics.networkDownSpeed),
                            tint: VitalsColorResolver.identityColor(for: .network),
                            buckets: downBuckets,
                            total: "Σ \(compactGB(metrics.networkTotalReceivedGB)) G"
                        ),
                        VitalsThroughputBandRow(
                            glyph: "↑",
                            liveValue: formatSpeed(metrics.networkUpSpeed),
                            tint: upColor,
                            buckets: upBuckets,
                            total: "Σ \(compactGB(metrics.networkTotalSentGB)) G"
                        )
                    ],
                    domain: netDomain,
                    scope: scope,
                    thresholds: effectiveThresholds,
                    nowLabel: "vitals.range.now".localized,
                    rangeFooter: "",
                    valueFormatter: rateFormatter,
                    extra: nil,
                    onCycle: { cycleScope(for: .io) },
                    headerDetailContent: AnyView(networkHeaderDetail(metrics: metrics, netColor: netColor))
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.networkBandNaturalHeight, alignment: .topLeading)
            }

            vitalsTile(tint: netColor, clipsContent: false) {
                wifiBand(metrics: metrics, netColor: netColor, grid: downBuckets)
                    .frame(height: Self.wifiBandNaturalHeight, alignment: .topLeading)
            }
            .zIndex(10)

            vitalsTile(tint: diskColor) {
                VitalsThroughputBand(
                    metric: .disk,
                    title: "DISK",
                    detail: detailWithRange(
                        "vitals.disk.bootDiskOnly".localized,
                        metric: .disk,
                        scope: scope
                    ),
                    headerValue: "\(Int((usedRatio * 100).rounded()))%",
                    tint: diskColor,
                    rows: [
                        VitalsThroughputBandRow(
                            glyph: "R",
                            liveValue: formatSpeed(metrics.diskReadBytesPerSec),
                            tint: VitalsColorResolver.identityColor(for: .disk),
                            buckets: readBuckets,
                            total: "Σ \(compactGB(metrics.diskReadTotalGB)) G"
                        ),
                        VitalsThroughputBandRow(
                            glyph: "W",
                            liveValue: formatSpeed(metrics.diskWriteBytesPerSec),
                            tint: writeColor,
                            buckets: writeBuckets,
                            total: "Σ \(compactGB(metrics.diskWriteTotalGB)) G"
                        )
                    ],
                    domain: diskDomain,
                    scope: scope,
                    thresholds: effectiveThresholds,
                    nowLabel: "vitals.range.now".localized,
                    rangeFooter: "",
                    valueFormatter: rateFormatter,
                    extra: AnyView(
                        VStack(alignment: .leading, spacing: 5) {
                            vitalsCompositionBar(segments: [
                                (usedGB, diskColor.opacity(0.75)),
                                (metrics.diskFreeGB, tokens.hudPrimaryInk.opacity(0.08))
                            ])
                            vitalsLegend([
                                ("USED", "\(compactGB(usedGB)) G", diskColor),
                                ("FREE", "\(compactGB(metrics.diskFreeGB)) G", tokens.hudPrimaryInk.opacity(0.8)),
                                ("TOTAL", "\(compactGB(metrics.diskTotalGB)) G", tokens.hudPrimaryInk.opacity(0.3))
                            ])
                        }
                    ),
                    onCycle: { cycleScope(for: .io) }
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.diskBandNaturalHeight, alignment: .topLeading)
            }

            if !externalVolumes.isEmpty {
                vitalsTile(tint: diskColor) {
                    externalVolumeStrip(volumes: externalVolumes, diskColor: diskColor)
                        .frame(height: Self.externalVolumeStripHeight, alignment: .leading)
                }
            }
        }
        .frame(height: split.content, alignment: .top)

        VStack(spacing: 0) {
            instruments
            if split.list >= Self.processListMinimumHeight {
                processListSection(
                    metrics: metrics,
                    height: split.list,
                    metric: .network
                )
            }
        }
    }

    /// Natural heights of the two throughput bands: header, two rows at their
    /// 20pt minimum, the footer, and the disk's composition legend.
    private static let networkBandNaturalHeight: CGFloat = 122
    private static let diskBandNaturalHeight: CGFloat = 148
    private static let wifiBandNaturalHeight: CGFloat = 72
    static let externalVolumeStripHeight: CGFloat = 28
    /// The range control, three bands and the three gaps between them.
    static let ioContentNaturalHeight: CGFloat =
        scopeControlHeight
        + networkBandNaturalHeight
        + wifiBandNaturalHeight
        + diskBandNaturalHeight
        + vitalsTileGap * 3

    private func networkHeaderDetail(
        metrics: HardwareVitalsInfo,
        netColor: Color
    ) -> some View {
        let canCopyLocalIP = !metrics.localIPAddress.isEmpty && metrics.localIPAddress != "—"
        return HStack(spacing: 4) {
            Button {
                guard canCopyLocalIP else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(metrics.localIPAddress, forType: .string)
                store.onToast?(
                    String(format: "vitals.network.copiedIP".localized, metrics.localIPAddress),
                    "doc.on.doc"
                )
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                Text("\(metrics.networkInterfaceName) · \(metrics.localIPAddress)")
                    .font(.system(size: 7.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(
                            cornerRadius: CGFloat(tokens.geometry.controlRadius),
                            style: .continuous
                        )
                        .fill(tokens.hudPrimaryInk.opacity(canCopyLocalIP ? 0.045 : 0))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canCopyLocalIP)
            .help("vitals.network.copyIP.help".localized)
            .accessibilityLabel("vitals.network.copyIP.help".localized)

            if let vpnInterface = metrics.activeVPNInterface {
                let vpnTint = tokens.successAccent.adaptiveInk(for: colorScheme)
                Text("VPN")
                    .font(.system(size: 6.5, weight: .bold, design: .monospaced))
                    .foregroundColor(vpnTint)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(
                            cornerRadius: CGFloat(tokens.geometry.controlRadius),
                            style: .continuous
                        )
                        .fill(vpnTint.opacity(0.16))
                    )
                    .overlay(
                        RoundedRectangle(
                            cornerRadius: CGFloat(tokens.geometry.controlRadius),
                            style: .continuous
                        )
                        .stroke(vpnTint.opacity(0.35), lineWidth: 0.5)
                    )
                    .fixedSize()
                    .help(String(format: "vitals.network.vpnHelp".localized, vpnInterface))
            }

            publicIPButton(netColor: netColor)
        }
    }

    @ViewBuilder
    private func publicIPButton(netColor: Color) -> some View {
        switch state.publicIPState {
        case .loaded(let ip):
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ip, forType: .string)
                store.onToast?(
                    String(format: "vitals.network.copiedIP".localized, ip),
                    "doc.on.doc"
                )
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "globe")
                        .font(.system(size: 7, weight: .semibold))
                    Text(ip)
                        .font(.system(size: 7, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                }
                .foregroundColor(netColor)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(
                    RoundedRectangle(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        style: .continuous
                    )
                    .fill(netColor.opacity(0.12))
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("vitals.network.publicIP.copyHelp".localized)
            .accessibilityLabel("vitals.network.publicIP.copyHelp".localized)

        case .loading:
            Image(systemName: "globe")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(netColor.opacity(0.6))
                .frame(width: 16, height: 14)

        case .idle, .failed:
            let helpKey = state.publicIPState == .failed
                ? "vitals.network.publicIP.failed"
                : "vitals.network.publicIP.fetchHelp"
            Button {
                let fetcher = publicIPFetcher
                Task { @MainActor in
                    await state.fetchPublicIP(using: fetcher)
                    if state.publicIPState == .failed {
                        store.onToast?("vitals.network.publicIP.failed".localized, "exclamationmark.triangle")
                    }
                }
            } label: {
                Image(systemName: "globe")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(
                        state.publicIPState == .failed
                            ? tokens.warningAccent.adaptiveInk(for: colorScheme)
                            : tokens.hudSecondaryInk
                    )
                    .frame(width: 16, height: 14)
                    .background(
                        RoundedRectangle(
                            cornerRadius: CGFloat(tokens.geometry.controlRadius),
                            style: .continuous
                        )
                        .fill(tokens.hudPrimaryInk.opacity(0.05))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(helpKey.localized)
            .accessibilityLabel(helpKey.localized)
        }
    }

    private func externalVolumeStrip(
        volumes: [ExternalVolumeItem],
        diskColor: Color
    ) -> some View {
        HStack(spacing: 6) {
            Text("vitals.disk.externalVolumes".localized)
                .font(.system(size: 7.5, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .fixedSize()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(volumes) { volume in
                        let isEjecting = externalVolumeService.ejectingIDs.contains(volume.id)
                        let freeGB = Double(volume.availableBytes) / 1_000_000_000.0
                        HStack(spacing: 4) {
                            Image(systemName: "externaldrive.fill")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(diskColor)
                            Text(volume.name)
                                .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)
                            if volume.totalBytes > 0 {
                                Text("\(compactGB(freeGB))G")
                                    .font(.system(size: 7.5, design: .monospaced))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .fixedSize()
                            }
                            Button {
                                Task { @MainActor in
                                    do {
                                        try await externalVolumeService.eject(volume)
                                        store.onToast?(
                                            String(format: "vitals.disk.ejectedToast".localized, volume.name),
                                            "eject.fill"
                                        )
                                    } catch {
                                        store.onToast?(
                                            String(format: "vitals.disk.ejectFailedToast".localized, volume.name),
                                            "exclamationmark.triangle"
                                        )
                                    }
                                }
                            } label: {
                                Image(systemName: "eject.fill")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundColor(isEjecting ? tokens.hudSecondaryInk.opacity(0.45) : tokens.hudPrimaryInk.opacity(0.85))
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(isEjecting)
                            .help(String(format: "vitals.disk.eject.help".localized, volume.name))
                            .accessibilityLabel(String(format: "vitals.disk.eject.help".localized, volume.name))
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(
                                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                                style: .continuous
                            )
                            .fill(tokens.hudPrimaryInk.opacity(0.05))
                        )
                        .overlay(
                            RoundedRectangle(
                                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                                style: .continuous
                            )
                            .stroke(tokens.cardBorder.opacity(0.45), lineWidth: 0.5)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func wifiBand(
        metrics: HardwareVitalsInfo,
        netColor: Color,
        grid: [VitalsBucket]
    ) -> some View {
        // `ssid()` returns nil without Location permission even while the
        // link is associated, so association is judged by the link facts the
        // OS does expose (RSSI / tx rate).
        let associated = metrics.wifiRSSI < 0 || metrics.wifiTransmitRateMbps > 0
        let networkName: String
        if !metrics.wifiSSID.isEmpty {
            networkName = "Wi-Fi: \(metrics.wifiSSID)"
        } else if associated {
            networkName = "Wi-Fi"
        } else {
            networkName = "Wi-Fi: " + "vitals.wifi.notConnected".localized
        }
        let latency = metrics.wifiLatencyMs.map { value in
            value < 10
                ? String(format: "%.1f ms", value)
                : "\(Int(value.rounded())) ms"
        } ?? "—"
        let loss = metrics.wifiPacketLossPercent
            .map { String(format: "%.1f%%", $0) } ?? "—"
        let speed = metrics.wifiTransmitRateMbps > 0
            ? "\(Int(metrics.wifiTransmitRateMbps.rounded())) Mbps"
            : "—"
        let rssiText = associated && metrics.wifiRSSI < 0
            ? "\(metrics.wifiRSSI) dBm"
            : "—"
        let channel = metrics.wifiChannel > 0
            ? (metrics.wifiBand.isEmpty
                ? "\(metrics.wifiChannel)"
                : "\(metrics.wifiChannel) (\(metrics.wifiBand))")
            : "—"
        let tint = wifiTint(metrics.wifiRSSI, associated: associated)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "wifi")
                    .font(.system(size: 10))
                    .foregroundColor(associated ? netColor : tokens.hudSecondaryInk)
                Text(networkName)
                    .font(tokens.bodyFont(size: 11, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(rssiText)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(tint)
                    .fixedSize(horizontal: true, vertical: false)
            }

            rssiStrip(points: vitals.wifiRSSIHistory, grid: grid, tint: netColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 24)

            HStack(spacing: 10) {
                wifiStat(label: "vitals.wifi.speed".localized, value: speed)
                wifiStat(label: "vitals.wifi.channel".localized, value: channel)
                wifiPingTargetDropdown(latency: latency, netColor: netColor)
                wifiStat(label: "vitals.wifi.loss".localized, value: loss)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// RSSI drawn at each sample's real time inside the network chart's
    /// window. Borrowing the window keeps the strip the same 30 seconds as
    /// the plot above it, while per-sample placement means a sample that is
    /// genuinely absent leaves a gap instead of being carried forward.
    private func rssiStrip(
        points: [VitalsHistoryPoint],
        grid: [VitalsBucket],
        tint: Color
    ) -> some View {
        var samples: [VitalsHistoryPoint] = []
        var placements: [Double] = []
        if let windowStart = grid.first?.start, let windowEnd = grid.last?.end {
            let span = windowEnd.timeIntervalSince(windowStart)
            if span > 0 {
                samples = points.filter {
                    $0.timestamp >= windowStart && $0.timestamp <= windowEnd
                }
                placements = samples.map {
                    min(max($0.timestamp.timeIntervalSince(windowStart) / span, 0), 1)
                }
            }
        }
        // -95 dBm is the bottom of the scale and -30 the top.
        let buckets = samples.map { sample in
            let dBm = sample.value
            return VitalsBucket(
                start: sample.timestamp,
                end: sample.timestamp,
                mean: dBm < 0 ? min(max((dBm + 95.0) / 65.0, 0.03), 1.0) : 0
            )
        }
        return VitalsColumnStrip(
            buckets: buckets,
            domain: .percentage,
            tint: tint,
            bucketColors: samples.map { sample in
                wifiTint(Int(sample.value.rounded()), associated: sample.value < 0)
            },
            placements: placements,
            metric: .network,
            thresholds: effectiveThresholds,
            hoveredIndex: .constant(nil),
            showsHover: false
        )
    }

    private func wifiTint(_ rssi: Int, associated: Bool) -> Color {
        guard associated, rssi < 0 else { return tokens.hudSecondaryInk }
        if rssi >= -50 { return tokens.successAccent }
        if rssi >= -70 { return VitalsColorResolver.warningYellow }
        return palette.dangerAccent
    }

    private func wifiPingTargetDropdown(latency: String, netColor: Color) -> some View {
        PurahDropdown(
            entries: pingTargetEntries,
            presentation: .inline(expandsUpward: false, alignTrailing: true),
            panelWidth: 164,
            panelMaxHeight: 160,
            triggerHeight: 16
        ) {
            HStack(spacing: 3) {
                Text(pingTargetShortLabel)
                    .font(.system(size: 8.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                Text(latency)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .fill(tokens.hudPrimaryInk.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .stroke(tokens.cardBorder.opacity(0.4), lineWidth: 0.5)
            )
        }
        .help("vitals.wifi.pingTarget.help".localized)
        .accessibilityLabel("vitals.wifi.pingTarget.help".localized)
    }

    private var pingTargetShortLabel: String {
        switch state.pingTarget {
        case .gateway: return "vitals.wifi.pingTarget.gateway".localized
        case .alidns: return "223.5.5.5"
        case .cloudflare: return "1.1.1.1"
        }
    }

    private var pingTargetEntries: [PurahDropdownEntry] {
        [
            .item(PurahDropdownItem(
                id: "ping-gateway",
                title: "vitals.wifi.pingTarget.gateway".localized,
                systemImage: "wifi.router",
                isSelected: state.pingTarget == .gateway,
                action: {
                    state.setPingTarget(.gateway)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "ping-alidns",
                title: "223.5.5.5",
                systemImage: "network",
                isSelected: state.pingTarget == .alidns,
                action: {
                    state.setPingTarget(.alidns)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "ping-cloudflare",
                title: "1.1.1.1",
                systemImage: "network",
                isSelected: state.pingTarget == .cloudflare,
                action: {
                    state.setPingTarget(.cloudflare)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            ))
        ]
    }

    private func fanControlDropdownPill(
        metrics: HardwareVitalsInfo,
        cpuColor: Color
    ) -> some View {
        let mode = hardwareControlService.status.fanMode
        let isManual = mode.isManualActive
        let isFuseTripped = hardwareControlService.status.thermalFuseTripped
        let accent = isFuseTripped ? palette.dangerAccent : (isManual ? cpuColor : tokens.hudSecondaryInk)
        let label: String = {
            if let rpm = metrics.fanRPM, rpm > 0 {
                return "\(rpm) RPM"
            }
            switch mode {
            case .auto: return "vitals.fan.auto".localized
            case .presetSilent: return "vitals.fan.silent".localized
            case .presetCool: return "vitals.fan.cool".localized
            case .presetMax: return "vitals.fan.max".localized
            case .manual(let ratio): return "\(Int((ratio * 100).rounded()))%"
            }
        }()

        return PurahDropdown(
            entries: fanControlEntries,
            presentation: .inline(expandsUpward: false, alignTrailing: true),
            panelWidth: 164,
            panelMaxHeight: 188,
            triggerHeight: 16
        ) {
            HStack(spacing: 3) {
                Image(systemName: isManual ? "fanblades.fill" : "fanblades")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(accent)
                ZStack(alignment: .trailing) {
                    Text("9999 RPM")
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .lineLimit(1)
                        .hidden()
                        .accessibilityHidden(true)
                    Text(label)
                        .font(.system(size: 7.5, weight: isManual ? .bold : .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundColor(isManual ? accent : tokens.hudPrimaryInk.opacity(0.85))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .fill(
                    isManual
                        ? accent.opacity(PurahHeaderMetrics.selectedFill)
                        : tokens.hudPrimaryInk.opacity(0.055)
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .stroke(
                    isManual ? accent.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                    lineWidth: 0.5
                )
            )
        }
        .help("vitals.fan.control.help".localized)
        .accessibilityLabel("vitals.fan.control.help".localized)
    }

    private var fanControlEntries: [PurahDropdownEntry] {
        let mode = hardwareControlService.status.fanMode
        return [
            .item(PurahDropdownItem(
                id: "fan-auto",
                title: "vitals.fan.auto".localized,
                systemImage: "fanblades",
                isSelected: mode == .auto,
                action: { selectHardwareFanMode(.auto) }
            )),
            .separator("fan-presets"),
            .item(PurahDropdownItem(
                id: "fan-silent",
                title: "vitals.fan.silent".localized,
                systemImage: "speaker.wave.1",
                isSelected: mode == .presetSilent,
                action: { selectHardwareFanMode(.presetSilent) }
            )),
            .item(PurahDropdownItem(
                id: "fan-manual-50",
                title: "vitals.fan.manual50".localized,
                systemImage: "gauge.medium",
                isSelected: mode == .manual(ratio: 0.5),
                action: { selectHardwareFanMode(.manual(ratio: 0.5)) }
            )),
            .item(PurahDropdownItem(
                id: "fan-cool",
                title: "vitals.fan.cool".localized,
                systemImage: "snowflake",
                isSelected: mode == .presetCool,
                action: { selectHardwareFanMode(.presetCool) }
            )),
            .item(PurahDropdownItem(
                id: "fan-max",
                title: "vitals.fan.max".localized,
                systemImage: "wind",
                isSelected: mode == .presetMax,
                action: { selectHardwareFanMode(.presetMax) }
            ))
        ]
    }

    private func selectHardwareFanMode(_ mode: SMCFanControlMode) {
        Task { @MainActor in
            let permissions = PermissionManager.shared
            if permissions.status(for: .hardwareControl) != .authorized {
                let granted = await permissions.requestAccess(for: .hardwareControl)
                if !granted {
                    store.onToast?("vitals.power.hardwareControl.approvalHint".localized, "lock.shield")
                    return
                }
            }
            let reply = await hardwareControlService.setFanMode(mode)
            if !reply.isConnected || reply.lastError != nil {
                store.onToast?(
                    reply.lastError ?? "vitals.power.hardwareControl.disconnected".localized,
                    "exclamationmark.triangle"
                )
            } else {
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            }
        }
    }

    private func wifiStat(label: String, value: String) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 8.5))
                .foregroundColor(tokens.hudSecondaryInk)
            Text(value)
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.hudPrimaryInk.opacity(0.8))
        }
    }

    // MARK: - Reusable UI Helpers
    @ViewBuilder
    private func breakdownPill(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.vertical, 2.5)
        .background(tokens.hudPrimaryInk.opacity(0.03))
        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
    }

    @ViewBuilder
    private func legendItem(title: String, value: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 4, height: 4)
            Text("\(title): \(value)")
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
        }
    }
}

