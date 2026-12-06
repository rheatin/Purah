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

private enum ProcessMetricThresholds {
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
    private let batteryHoverPreview: Int?
    /// Test seam for the ribbon's wall-clock cells.
    private let renderNow: Date?
    /// Test seam for the state points behind the ribbon and the battery cell.
    private let batteryStateOverride: [VitalsHistoryPoint]?
    /// Test seam for a hovered column in the Compute bands.
    private let columnHoverPreviews: [VitalsMetricType: Int]
    /// Test seam for the process table, which otherwise needs a live kernel
    /// sample to render a row.
    private let processesOverride: [ProcessInfoItem]?
    @State private var overviewHover: VitalsOverviewHover?
    @State private var hoveredBatteryCell: Int?
    @State private var hoveredProcessID: Int32?

    @Environment(\.colorScheme) private var colorScheme

    private var vitals: HardwareVitalsService {
        service
    }
    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens {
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
    }

    /// Test seam: a drawer reads one service instance, so a probe-injected
    /// service (for example a desktop with no battery) can be rendered without
    /// touching the app-wide singleton.
    init(
        state: VitalsPluginState,
        store: PurahWorkspaceStore,
        service: HardwareVitalsService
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
        processesOverride: [ProcessInfoItem]? = nil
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

    private func detailWithRange(
        _ detail: String,
        metric: VitalsMetricType,
        scope: VitalsTimeScope
    ) -> String {
        let range = VitalsColumnFormatting.duration(scope.durationSeconds)
        return detail.isEmpty ? range : "\(detail) · \(range)"
    }

    private func cycleScope(for tab: VitalsDashboardTab) {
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

    private func batteryRibbonCells(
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
        .onAppear {
            vitals.isDrawerVisible = true
            state.mount(store: store)
            vitals.startMonitoring(interval: TimeInterval(state.samplingIntervalSeconds))
            // Every tab now has a process list under its instruments, so the
            // drawer keeps one process sample warm while it is on screen.
            let shouldSampleProcesses = !state.isProcessListPaused
            vitals.setProcessesTabVisible(shouldSampleProcesses)
            state.refreshMetrics(includeProcesses: shouldSampleProcesses)
        }
        .onDisappear {
            vitals.isDrawerVisible = false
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
                miniStatusPill(
                    title: "NET/BAT",
                    icon: batteryIcon(level: metrics.batteryLevel, isCharging: metrics.isCharging),
                    value: "\(metrics.batteryLevel)%",
                    ratio: Double(metrics.batteryLevel) / 100.0,
                    color: powerColor,
                    detail: formatSpeed(metrics.networkDownSpeed)
                )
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
                        )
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
                        )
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
                        )
                    )
                }

                vitalsTile(tint: powerColor) {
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
                        )
                    )
                }
            }
            .frame(height: Self.overviewCellNaturalHeight)

            vitalsTile(tint: netColor) {
                overviewNetworkBand(metrics: metrics)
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
    private static let vitalsTileGap: CGFloat = 6
    /// The page-wide time-window control above the instruments.
    private static let scopeControlHeight: CGFloat = 18
    /// The two cell rows, the network band, the machine-facts grid and the
    /// three gaps between them: what the tab draws before the process list
    /// starts.
    private static let overviewContentNaturalHeight: CGFloat =
        overviewCellNaturalHeight * 2
        + overviewNetworkNaturalHeight
        + overviewSystemInfoHeight
        + vitalsTileGap * 3
    /// A list header plus at least one row; below this, the drawer is simply
    /// too short to show a process list and the instruments own the height.
    private static let processListMinimumHeight: CGFloat =
        VitalsProcessListBudget.headerHeight
        + VitalsProcessListBudget.rowPitch
        + 12

    func overviewCell(
        title: String,
        value: String,
        tint: Color,
        detail: String,
        hoverMetric: VitalsMetricType? = nil,
        plot: AnyView,
        spokenLabel: String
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
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            plot
            .frame(maxHeight: .infinity)
            .frame(minHeight: 20)

            Text(displayedDetail)
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
    private func vitalsTile<Content: View>(
        tint: Color?,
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

        return content()
            // Fill the frame the call site set, so the tile's fill and stroke
            // cover the whole slot rather than only the content's natural
            // height. Every call site gives the tile an explicit height.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(shape)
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
                }
            }
            .overlay {
                ZStack {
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

    // MARK: - Shared Sheet Grammar

    private func vitalsBandHeader(
        title: String,
        detail: String = "",
        value: String = "",
        tint: Color,
        valueSize: CGFloat = 14
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                .lineLimit(1)
            if !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 7.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if !value.isEmpty {
                Text(value)
                    .font(.system(size: valueSize, weight: .bold, design: .monospaced))
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    /// One time window per dashboard, drawn above the instruments so the
    /// choice is explicit. A click on any band still cycles the same page
    /// value, but the chart is no longer the only place the choice lives.
    private func vitalsScopeRow(
        for tab: VitalsDashboardTab,
        tint: Color
    ) -> some View {
        let segments: [PurahSegmentedTabs<VitalsTimeScope>.Segment] =
            VitalsTimeScope.allCases.map { scope in
                .init(scope, title: scope.displayName)
            }

        return PurahSegmentedTabs(
            segments: segments,
            selection: state.scope(for: tab),
            tint: tint,
            height: Self.scopeControlHeight,
            minSegmentWidth: 28
        ) { scope in
            state.setScope(scope, for: tab)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        }
        .help("vitals.scope.cycleHint".localized)
        .frame(height: Self.scopeControlHeight)
    }

    private func vitalsLegend(_ items: [(String, String, Color)]) -> some View {
        HStack(spacing: 9) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 3) {
                    Circle()
                        .fill(item.2)
                        .frame(width: 4.5, height: 4.5)
                    Text(item.0)
                        .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                    Text(item.1)
                        .font(.system(size: 7, weight: .bold, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.8))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
        }
    }

    private func vitalsCompositionBar(
        segments: [(Double, Color)],
        height: CGFloat = 7
    ) -> some View {
        GeometryReader { geo in
            let total = max(segments.reduce(0) { $0 + $1.0 }, 0.0001)
            HStack(spacing: 1.5) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    Rectangle()
                        .fill(segment.1)
                        .frame(width: max(geo.size.width * CGFloat(segment.0 / total) - 1.5, 2))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
        }
        .frame(height: height)
    }

    private var vitalsHairline: some View {
        Rectangle()
            .fill(tokens.hudPrimaryInk.opacity(0.10))
            .frame(height: 0.6)
    }

    private func vitalsDetailCells(_ cells: [(String, String)]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                VStack(alignment: .leading, spacing: 1) {
                    Text(cell.0)
                        .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                    Text(cell.1)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Both rows of a band share one log domain: 1 KB/s at the bottom and a
    /// nice-number ceiling above the busiest bucket, never below 1 MB/s.
    private func throughputDomain(_ series: [[VitalsBucket]]) -> VitalsColumnDomain {
        let maximumBytes = series.flatMap { $0 }.map(\.mean).max() ?? 0
        let ceilingBytes = VitalsThroughputDomain.ceiling(for: max(maximumBytes, 0))
        return .log(lower: 1_024, upper: ceilingBytes)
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

            vitalsTile(tint: cpuColor) {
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
                    previewHoveredIndex: columnHoverPreviews[.cpu]
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.cpuBandNaturalHeight, alignment: .topLeading)
            }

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
        // The plots keep their natural height; surplus height goes to the
        // network process list below them.
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: Self.ioContentNaturalHeight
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
                    onCycle: { cycleScope(for: .io) }
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .frame(height: Self.networkBandNaturalHeight, alignment: .topLeading)
            }

            vitalsTile(tint: netColor) {
                wifiBand(metrics: metrics, netColor: netColor, grid: downBuckets)
                    .frame(height: Self.wifiBandNaturalHeight, alignment: .topLeading)
            }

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
    /// The range control, three bands and the three gaps between them.
    private static let ioContentNaturalHeight: CGFloat =
        scopeControlHeight
        + networkBandNaturalHeight
        + wifiBandNaturalHeight
        + diskBandNaturalHeight
        + vitalsTileGap * 3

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
                wifiStat(label: "vitals.wifi.latency".localized, value: latency)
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

    // MARK: - Tab: Power

    @ViewBuilder
    private func powerTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        Group {
            if metrics.batteryIsPresent {
                batterySheet(
                    metrics: metrics,
                    availableHeight: availableHeight,
                    cpuColor: cpuColor,
                    ramColor: ramColor,
                    diskColor: diskColor,
                    powerColor: powerColor,
                    netColor: netColor
                )
            } else {
                noBatterySheet(metrics: metrics, powerColor: powerColor)
            }
        }
        .padding(.horizontal, 2)
    }

    private func batterySheet(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat,
        cpuColor: Color,
        ramColor: Color,
        diskColor: Color,
        powerColor: Color,
        netColor: Color
    ) -> some View {
        let state = batteryState(metrics)
        let capacity = capacityWh(metrics)
        let showsFlow = showsPowerFlow(metrics)
        // The battery instruments are fixed: bars, the ribbon, the flow
        // columns and CAPACITY keep their natural height at every drawer
        // size. The extra height belongs to the energy process list.
        let naturalContent = Self.scopeControlHeight
            + Self.batteryBandNaturalHeight
            + Self.powerDetailNaturalHeight
            + Self.vitalsTileGap * 2
            + (showsFlow
                ? Self.powerFlowNaturalHeight + Self.vitalsTileGap
                : 0)
            + (capacity != nil
                ? Self.capacityBandNaturalHeight + Self.vitalsTileGap
                : 0)
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: naturalContent
        )

        let instruments = VStack(spacing: Self.vitalsTileGap) {
            vitalsScopeRow(
                for: .power,
                tint: VitalsColorResolver.powerIdentity.adaptiveInk(for: colorScheme)
            )

            vitalsTile(tint: powerColor) {
                batteryBand(metrics: metrics, state: state, powerColor: powerColor)
                    .frame(height: Self.batteryBandNaturalHeight)
            }

            if showsFlow {
                vitalsTile(tint: powerColor) {
                    powerFlowBand(
                        metrics: metrics,
                        powerColor: powerColor
                    )
                    .frame(height: Self.powerFlowNaturalHeight)
                }
            }

            if let capacity {
                vitalsTile(tint: powerColor) {
                    capacityBand(
                        metrics: metrics,
                        maxWh: capacity.max,
                        designWh: capacity.design,
                        powerColor: powerColor
                    )
                    .frame(height: Self.capacityBandNaturalHeight)
                }
            }

            vitalsTile(tint: nil) {
                vitalsDetailCells(powerDetailCells(metrics))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(height: Self.powerDetailNaturalHeight)
            }
        }
        .frame(height: split.content, alignment: .top)

        return VStack(spacing: 0) {
            instruments
            if split.list >= Self.processListMinimumHeight {
                processListSection(
                    metrics: metrics,
                    height: split.list,
                    metric: .power
                )
            }
        }
    }

    private static let batteryBandNaturalHeight: CGFloat = 96
    private static let powerFlowNaturalHeight: CGFloat = 103
    private static let capacityBandNaturalHeight: CGFloat = 62
    private static let powerDetailNaturalHeight: CGFloat = 30

    private func batteryBand(
        metrics: HardwareVitalsInfo,
        state: BatteryState,
        powerColor: Color
    ) -> some View {
        let scope = self.state.scope(for: VitalsDashboardTab.power)
        let now = renderNow ?? Date()
        let ribbonCells = batteryRibbonCells(scope: scope, now: now)
        let hoveredCellIndex = hoveredBatteryCell ?? batteryHoverPreview
        let footerText = VitalsColumnFormatting.batteryRibbonReadout(
            cells: ribbonCells,
            index: hoveredCellIndex ?? -1
        ) ?? batteryFooter(metrics, state: state)

        return VStack(alignment: .leading, spacing: 5) {
            vitalsBandHeader(
                title: "BATTERY",
                detail: detailWithRange(state.label, metric: .power, scope: scope),
                value: "\(metrics.batteryLevel)%",
                tint: powerColor
            )
            vitalsCompositionBar(
                segments: [
                    (Double(metrics.batteryLevel) / 100.0, powerColor),
                    (1.0 - Double(metrics.batteryLevel) / 100.0, tokens.hudPrimaryInk.opacity(0.12))
                ]
            )
            VitalsStateRibbon(
                cells: ribbonCells,
                hoveredIndex: $hoveredBatteryCell,
                previewHoveredIndex: batteryHoverPreview
            )
                .frame(height: 7)
                .contentShape(Rectangle())
                .onTapGesture {
                    cycleScope(for: .power)
                }
            VitalsStateRibbonLegend()
            HStack(spacing: 5) {
                Text(footerText)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 7.5, design: .monospaced))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func showsPowerFlow(_ metrics: HardwareVitalsInfo) -> Bool {
        metrics.powerSystemWatts > 0
            || metrics.powerAdapterWatts > 0
            || metrics.batteryChargeWatts != 0
    }

    private func powerFlowBand(
        metrics: HardwareVitalsInfo,
        powerColor: Color
    ) -> some View {
        let onAC = metrics.powerSource == "AC Power"
        let systemWatts: Double = {
            if metrics.powerSystemWatts > 0 { return metrics.powerSystemWatts }
            return onAC ? 0 : max(-metrics.batteryChargeWatts, 0)
        }()
        let batteryWatts = metrics.batteryChargeWatts
        let batteryBar = onAC ? max(batteryWatts, 0) : 0

        var segments: [(Double, Color)] = []
        if systemWatts > 0 {
            segments.append((systemWatts, powerColor.opacity(0.85)))
        }
        if batteryBar > 0 {
            segments.append((batteryBar, VitalsColorResolver.warningYellow.opacity(0.85)))
        }

        return VStack(alignment: .leading, spacing: 5) {
            vitalsBandHeader(
                title: "vitals.power.flowTitle".localized,
                detail: metrics.powerSource.uppercased(),
                value: systemWatts > 0 ? formatWatts(systemWatts) : "",
                tint: powerColor
            )
            if !segments.isEmpty {
                vitalsCompositionBar(segments: segments)
            }
            HStack(alignment: .top, spacing: 10) {
                powerFlowColumn(
                    label: "vitals.power.adapter".localized,
                    value: metrics.powerAdapterWatts > 0
                        ? formatAdapterWatts(metrics.powerAdapterWatts)
                        : "—",
                    caption: "vitals.power.adapterCaption".localized,
                    tint: tokens.hudPrimaryInk.opacity(0.55)
                )
                powerFlowColumn(
                    label: "vitals.power.system".localized,
                    value: formatWatts(systemWatts),
                    caption: "vitals.power.systemCaption".localized,
                    tint: powerColor
                )
                powerFlowColumn(
                    label: "vitals.power.batteryLoad".localized,
                    value: formatSignedWatts(batteryWatts),
                    caption: "vitals.power.batteryCaption".localized,
                    tint: VitalsColorResolver.warningYellow
                )
            }
            .frame(maxHeight: .infinity, alignment: .center)
            Group {
                if onAC, systemWatts > 0 {
                    Text(String(
                        format: "vitals.power.input".localized,
                        String(format: "%.1f", systemWatts),
                        String(format: "%.2f", metrics.powerSystemVolts),
                        String(format: "%.3f", metrics.powerSystemAmps)
                    ))
                } else if !onAC {
                    Text(onBatteryFlowFooter(metrics))
                }
            }
            .font(.system(size: 7.5, design: .monospaced))
            .foregroundColor(tokens.hudSecondaryInk)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func powerFlowColumn(
        label: String,
        value: String,
        caption: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(caption)
                .font(.system(size: 7.5, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func onBatteryFlowFooter(_ metrics: HardwareVitalsInfo) -> String {
        var pieces = ["vitals.power.onBattery".localized]
        if metrics.batteryVoltageVolts > 0 {
            pieces.append(String(
                format: "vitals.power.volts".localized,
                String(format: "%.1f", metrics.batteryVoltageVolts)
            ))
            pieces.append(String(
                format: "%.2f A",
                abs(metrics.batteryChargeWatts) / metrics.batteryVoltageVolts
            ))
        }
        return pieces.joined(separator: " · ")
    }

    private func capacityWh(
        _ metrics: HardwareVitalsInfo
    ) -> (max: Double, design: Double)? {
        guard metrics.batteryVoltageVolts > 0 else { return nil }
        let maxWh = metrics.batteryMaxCapacityMAh / 1000.0 * metrics.batteryVoltageVolts
        let designWh = metrics.batteryDesignCapacityMAh / 1000.0 * metrics.batteryVoltageVolts
        guard maxWh > 0, designWh > 0 else { return nil }
        return (maxWh, designWh)
    }

    private func capacityBand(
        metrics: HardwareVitalsInfo,
        maxWh: Double,
        designWh: Double,
        powerColor: Color
    ) -> some View {
        let lostWh = max(designWh - maxWh, 0)
        var segments: [(Double, Color)] = [(maxWh, powerColor.opacity(0.85))]
        if lostWh > 0 {
            segments.append((lostWh, tokens.hudPrimaryInk.opacity(0.10)))
        }

        return VStack(alignment: .leading, spacing: 5) {
            vitalsBandHeader(
                title: "vitals.power.capacityTitle".localized,
                value: "\(formatWh(maxWh)) Wh",
                tint: powerColor
            )
            vitalsCompositionBar(segments: segments)
            vitalsLegend([
                ("vitals.power.maxLabel".localized, "\(formatWh(maxWh)) Wh", powerColor),
                ("vitals.power.designLabel".localized, "\(formatWh(designWh)) Wh", tokens.hudPrimaryInk.opacity(0.35)),
                ("vitals.power.lostLabel".localized, "\(formatWh(lostWh)) Wh", tokens.hudPrimaryInk.opacity(0.2))
            ])
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func powerDetailCells(_ metrics: HardwareVitalsInfo) -> [(String, String)] {
        [
            ("vitals.power.health".localized, "\(metrics.batteryHealthPercent)%"),
            ("vitals.power.cycles".localized, "\(metrics.batteryCycleCount)"),
            ("vitals.power.temp".localized, String(
                format: "%.0f °C",
                metrics.batteryTemperatureCelsius
            )),
            ("vitals.power.condition".localized, metrics.batteryCondition)
        ]
    }

    private func formatWatts(_ value: Double) -> String {
        String(format: "%.1f W", value)
    }

    /// A negotiated adapter rating is a round number, so 100 W earns no
    /// trailing zero; a rating that really carries a decimal keeps it.
    private func formatAdapterWatts(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded()
            ? String(format: "%.0f W", tenths)
            : String(format: "%.1f W", tenths)
    }

    private func formatSignedWatts(_ value: Double) -> String {
        return String(format: "%+.1f W", value)
    }

    private func formatWh(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private func noBatterySheet(
        metrics: HardwareVitalsInfo,
        powerColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            vitalsBandHeader(
                title: "BATTERY",
                detail: "vitals.power.noBattery".localized,
                tint: powerColor
            )
            Text(String(
                format: "vitals.power.noBatteryDetail".localized,
                metrics.thermalStateLabel
            ))
            .font(.system(size: 7.5, design: .monospaced))
            .foregroundColor(tokens.hudSecondaryInk)
            .lineLimit(2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @MainActor
    private enum BatteryState {
        case charging
        case onBattery
        case fullyCharged

        var label: String {
            switch self {
            case .charging: "vitals.power.charging".localized
            case .onBattery: "vitals.power.onBattery".localized
            case .fullyCharged: "vitals.power.fullyCharged".localized
            }
        }
    }

    private func batteryState(_ metrics: HardwareVitalsInfo) -> BatteryState {
        if metrics.batteryLevel >= 100,
           !metrics.isCharging,
           metrics.powerSource == "AC Power" {
            return .fullyCharged
        }
        return metrics.isCharging ? .charging : .onBattery
    }

    private func batteryFooter(
        _ metrics: HardwareVitalsInfo,
        state: BatteryState
    ) -> String {
        var pieces: [String] = [metrics.powerSource.uppercased()]

        if state != .fullyCharged,
           let minutes = metrics.batteryTimeRemainingMinutes,
           minutes > 0 {
            let time = String(format: "%d:%02d", minutes / 60, minutes % 60)
            let key = state == .charging
                ? "vitals.power.timeToFull"
                : "vitals.power.timeLeft"
            pieces.append(String(format: key.localized, time))
        }

        if metrics.batteryVoltageVolts > 0 {
            pieces.append(String(
                format: "vitals.power.volts".localized,
                String(format: "%.1f", metrics.batteryVoltageVolts)
            ))
        }

        return pieces.joined(separator: " · ")
    }

    // MARK: - Tab: Processes
    private func processesTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat
    ) -> some View {
        let metric = state.processSortMetric
        let contentHeight = max(availableHeight - 14, 0)
        let processes = processesOverride ?? state.displayedProcesses(live: metrics.topProcesses)
        // The drawer decides whether the list scrolls; the scroll view itself
        // is lazy so all 500+ sampled processes are reachable without building
        // every row up front.
        let rowsThatFit = VitalsProcessListBudget.rowsThatFit(available: contentHeight)
        let visibleRows = ProcessInspectorRanking.ranked(
            processes,
            by: metric,
            limit: processes.count
        )
        let needsScroll = processes.count > rowsThatFit

        // The bar is a relative ranking inside the visible list; the number
        // carries the absolute truth. A zero value stays a zero-width bar.
        let largest = visibleRows.map { metric.value(for: $0) }.max() ?? 0
        let scale = max(largest, 0.000_001)
        let tint = processAccent
        let segments: [PurahSegmentedTabs<ProcessSortMetric>.Segment] =
            ProcessSortMetric.allCases.map { candidate in
                .init(candidate, title: candidate.title)
            }

        return vitalsTile(tint: nil) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("vitals.topProcesses".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                            .lineLimit(1)
                        processSummaryText(count: processes.count, fontSize: 7.5)
                    }

                    PurahSegmentedTabs(
                        segments: segments,
                        selection: metric,
                        tint: tint,
                        height: Self.scopeControlHeight,
                        minSegmentWidth: 24
                    ) { candidate in
                        state.setProcessSortMetric(candidate)
                    }

                    processListPauseButton(liveProcesses: metrics.topProcesses)
                }

                if visibleRows.isEmpty {
                    processEmptyState(tint: tint)
                } else if needsScroll {
                    PurahScrollableBody {
                        LazyVStack(spacing: 0) {
                            processRows(
                                visibleRows,
                                metric: metric,
                                scale: scale
                            )
                        }
                    }
                    // The scroll view owns every point the header leaves over.
                    // Sizing it to `rowsThatFit * rowPitch` instead left the
                    // remainder of the card as dead space below the last row.
                    .frame(maxHeight: .infinity)
                } else {
                    VStack(spacing: 0) {
                        processRows(
                            visibleRows,
                            metric: metric,
                            scale: scale
                        )
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // A fixed height, not a minimum: the tile lives inside a scroll view,
        // so a minimum would let the tile stretch while its content stayed at
        // its natural height, leaving a void at the bottom of the card.
        .frame(height: max(availableHeight, 0), alignment: .top)
    }

    private func toggleProcessListPause(liveProcesses: [ProcessInfoItem]) {
        let current = processesOverride ?? liveProcesses
        state.toggleProcessListPause(currentProcesses: current)
        vitals.setProcessesTabVisible(!state.isProcessListPaused)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func processSummaryText(count: Int, fontSize: CGFloat) -> some View {
        let isPaused = state.isProcessListPaused
        let summary = isPaused
            ? String(format: "vitals.processes.pausedSummary".localized, count)
            : String(format: "vitals.process.summary".localized, count, state.samplingIntervalSeconds)
        return Text(summary)
            .font(.system(size: fontSize, design: .monospaced))
            .foregroundColor(
                isPaused
                    ? tokens.warningAccent.adaptiveInk(for: colorScheme)
                    : tokens.hudSecondaryInk
            )
            .lineLimit(1)
    }

    private func processListPauseButton(liveProcesses: [ProcessInfoItem]) -> some View {
        let isPaused = state.isProcessListPaused
        let pauseTint = tokens.warningAccent.adaptiveInk(for: colorScheme)
        let helpText = isPaused
            ? "vitals.processes.resume.help".localized
            : "vitals.processes.pause.help".localized
        return Button {
            toggleProcessListPause(liveProcesses: liveProcesses)
        } label: {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(isPaused ? pauseTint : tokens.hudSecondaryInk)
                .frame(width: 20, height: Self.scopeControlHeight)
                .background(
                    RoundedRectangle(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        style: .continuous
                    )
                    .fill(
                        isPaused
                            ? pauseTint.opacity(PurahHeaderMetrics.selectedFill)
                            : tokens.hudPrimaryInk.opacity(0.06)
                    )
                )
                .overlay(
                    RoundedRectangle(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        style: .continuous
                    )
                    .stroke(
                        isPaused ? pauseTint.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                        lineWidth: 0.5
                    )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.tactile)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private func processEmptyState(tint: Color) -> some View {
        VStack(spacing: 5) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint.opacity(0.7))
            Text("vitals.process.empty".localized)
                .font(tokens.bodyFont(size: 9, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func processRows(
        _ rows: [ProcessInfoItem],
        metric: ProcessSortMetric,
        scale: Double
    ) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, proc in
            processRow(
                proc,
                rank: index + 1,
                metric: metric,
                scale: scale,
                isHovered: hoveredProcessID == proc.id
            )
            // The row carries the separator as an overlay so the pitch the
            // budget divides by is exactly the pitch the list lays out at.
            // A stacked hairline used to add 0.5pt per row, which drifted the
            // list off the budget and left a dead band at the card's bottom.
            .overlay(alignment: .top) {
                if index > 0 {
                    Rectangle()
                        .fill(tokens.cardBorder.opacity(0.55))
                        .frame(height: VitalsProcessListBudget.separatorHeight)
                        .padding(.leading, 22)
                }
            }
            .frame(height: VitalsProcessListBudget.rowHeight)
            .onHover { hovering in
                if hovering {
                    hoveredProcessID = proc.id
                } else if hoveredProcessID == proc.id {
                    hoveredProcessID = nil
                }
            }
        }
    }

    /// The flexible half of a tab: as many ranked rows as the leftover height
    /// really holds. The header names the sort, so "Process Inspector" plus a
    /// CPU/NET/PWR chip reads as "top processes by that metric".
    private func processListSection(
        metrics: HardwareVitalsInfo,
        height: CGFloat,
        metric: ProcessSortMetric
    ) -> some View {
        let rows = VitalsProcessListBudget.rowsThatFit(available: max(height - 12, 0))
        let processes = processesOverride ?? state.displayedProcesses(live: metrics.topProcesses)
        let visibleRows = ProcessInspectorRanking.ranked(
            processes,
            by: metric,
            limit: rows
        )
        let largest = visibleRows.map { metric.value(for: $0) }.max() ?? 0
        let scale = max(largest, 0.000_001)

        let tint = processAccent
        let pauseTint = tokens.warningAccent.adaptiveInk(for: colorScheme)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("vitals.topProcesses".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    processSummaryText(count: processes.count, fontSize: 7)
                }

                Text(metric.title)
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .foregroundColor(tint)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(tint.opacity(0.14))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .fixedSize()

                if state.isProcessListPaused {
                    Text("vitals.processes.pausedBadge".localized)
                        .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                        .foregroundColor(pauseTint)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(pauseTint.opacity(0.16))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .fixedSize()
                }

                Spacer(minLength: 4)

                processListPauseButton(liveProcesses: metrics.topProcesses)

                Button {
                    withAnimation(PurahMotionPolicy.tabSwitch) {
                        state.dashboardTab = .processes
                    }
                } label: {
                    Text("vitals.viewAll".localized)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundColor(tint)
                        .fixedSize()
                }
                .buttonStyle(.plain)
            }

            if visibleRows.isEmpty {
                processEmptyState(tint: tint)
                    .frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    processRows(
                        visibleRows,
                        metric: metric,
                        scale: scale
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(height: height, alignment: .topLeading)
        .overlay(alignment: .top) { vitalsHairline }
    }

    private func processRow(
        _ proc: ProcessInfoItem,
        rank: Int,
        metric: ProcessSortMetric,
        scale: Double,
        isHovered: Bool
    ) -> some View {
        let alarmColor = processAlarmColor(proc, metric: metric)
        let statusColor = alarmColor ?? processAccent
        let split = processBarSplit(for: proc, metric: metric)
        let splitColors: (Color, Color)? = split == nil
            ? nil
            : (processAccent, processSecondaryAccent)
        return HStack(spacing: 6) {
            Text(String(format: "%02d", rank))
                .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                .foregroundColor(tokens.hudSecondaryInk.opacity(0.65))
                .frame(width: 16, alignment: .trailing)

            Circle()
                .fill(statusColor)
                .frame(width: 4.5, height: 4.5)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(proc.name)
                        .font(tokens.bodyFont(size: 9.5, weight: .medium))
                        .lineLimit(1)
                    Text("pid \(proc.id)")
                        .font(.system(size: 7.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                }

                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(tokens.hudPrimaryInk.opacity(0.06))
                        if let split, let splitColors, alarmColor == nil {
                            let widths = ProcessBarSplitter.widths(
                                first: split.first,
                                second: split.second,
                                scale: scale,
                                trackWidth: g.size.width
                            )
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(splitColors.0)
                                    .frame(
                                        width: CGFloat(widths.first),
                                        height: g.size.height
                                    )
                                Rectangle()
                                    .fill(splitColors.1)
                                    .frame(
                                        width: CGFloat(widths.second),
                                        height: g.size.height
                                    )
                            }
                            .frame(width: CGFloat(widths.total), height: g.size.height, alignment: .leading)
                            .clipShape(Capsule())
                        } else {
                            let width = ProcessBarSplitter.width(
                                value: metric.value(for: proc),
                                scale: scale,
                                trackWidth: g.size.width
                            )
                            Capsule()
                                .fill(statusColor)
                                .frame(width: CGFloat(width))
                        }
                    }
                }
                .frame(height: 2.5)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 1) {
                Text(primaryProcessValue(for: proc, metric: metric))
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(secondaryProcessValue(for: proc, metric: metric))
                    .font(.system(size: 7.5, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            if proc.id != 1 {
                Button {
                    vitals.killProcess(pid: proc.id)
                    if state.isProcessListPaused {
                        state.removeFrozenProcess(pid: proc.id)
                    }
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(
                            isHovered
                                ? palette.dangerAccent
                                : tokens.hudSecondaryInk.opacity(0.45)
                        )
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.tactile)
                .help("vitals.kill".localized)
                .accessibilityLabel("vitals.kill".localized)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                style: .continuous
            )
            .fill(tokens.hudPrimaryInk.opacity(isHovered ? 0.055 : 0))
        )
        .contentShape(Rectangle())
    }

    private func processAlarmColor(
        _ process: ProcessInfoItem,
        metric: ProcessSortMetric
    ) -> Color? {
        switch metric {
        case .cpu:
            if process.cpuPercent > ProcessMetricThresholds.cpuDangerPercent {
                return palette.dangerAccent
            }
            if process.cpuPercent > ProcessMetricThresholds.cpuWarningPercent {
                return VitalsColorResolver.warningYellow
            }
        case .memory:
            if process.memoryPercent > ProcessMetricThresholds.memoryDangerPercent {
                return palette.dangerAccent
            }
            if process.memoryPercent > ProcessMetricThresholds.memoryWarningPercent {
                return VitalsColorResolver.warningYellow
            }
        case .network:
            let total = process.networkDownBytesPerSecond + process.networkUpBytesPerSecond
            if total > ProcessMetricThresholds.networkDangerBytesPerSecond {
                return palette.dangerAccent
            }
            if total > ProcessMetricThresholds.networkWarningBytesPerSecond {
                return VitalsColorResolver.warningYellow
            }
        case .disk:
            let total = process.diskReadBytesPerSecond + process.diskWriteBytesPerSecond
            if total > ProcessMetricThresholds.diskDangerBytesPerSecond {
                return palette.dangerAccent
            }
            if total > ProcessMetricThresholds.diskWarningBytesPerSecond {
                return VitalsColorResolver.warningYellow
            }
        case .power:
            if process.energyWatts > ProcessMetricThresholds.powerDangerWatts {
                return palette.dangerAccent
            }
            if process.energyWatts > ProcessMetricThresholds.powerWarningWatts {
                return VitalsColorResolver.warningYellow
            }
        }
        return nil
    }

    /// The process table is chrome, not an instrument: its bars and dots take
    /// the theme's accent instead of the fixed CPU/GPU/RAM identity hues, so a
    /// green NET sort in a blue-accent theme no longer fights the chrome.
    /// Threshold breaches still override with the warning/danger colours.
    private var processAccent: Color {
        tokens.primaryAccent.adaptiveInk(for: colorScheme)
    }

    /// The second half of a down/up or read/write split, kept in the theme's
    /// secondary ink so the two directions stay legible without a third hue.
    private var processSecondaryAccent: Color {
        tokens.hudSecondaryInk.adaptiveInk(for: colorScheme)
    }

    private func processBarSplit(
        for process: ProcessInfoItem,
        metric: ProcessSortMetric
    ) -> (first: Double, second: Double)? {
        switch metric {
        case .network:
            return (
                process.networkDownBytesPerSecond,
                process.networkUpBytesPerSecond
            )
        case .disk:
            return (
                process.diskReadBytesPerSecond,
                process.diskWriteBytesPerSecond
            )
        case .cpu, .memory, .power:
            return nil
        }
    }

    private func primaryProcessValue(for process: ProcessInfoItem, metric: ProcessSortMetric) -> String {
        switch metric {
        case .cpu:
            return "CPU \(String(format: "%.1f", process.cpuPercent))%"
        case .memory:
            return "\(formatProcessMemory(process.memoryMB)) · \(Int(process.memoryPercent.rounded()))%"
        case .network:
            if process.networkUpBytesPerSecond > process.networkDownBytesPerSecond {
                return "↑ \(formatProcessSpeed(process.networkUpBytesPerSecond))"
            }
            return "↓ \(formatProcessSpeed(process.networkDownBytesPerSecond))"
        case .disk:
            if process.diskWriteBytesPerSecond > process.diskReadBytesPerSecond {
                return "W \(formatProcessSpeed(process.diskWriteBytesPerSecond))"
            }
            return "R \(formatProcessSpeed(process.diskReadBytesPerSecond))"
        case .power:
            return String(format: "%.2f W", process.energyWatts)
        }
    }

    private func secondaryProcessValue(for process: ProcessInfoItem, metric: ProcessSortMetric) -> String {
        switch metric {
        case .cpu:
            return formatProcessMemory(process.memoryMB)
        case .memory:
            return "CPU \(String(format: "%.1f", process.cpuPercent))%"
        case .network:
            let other = process.networkUpBytesPerSecond > process.networkDownBytesPerSecond
                ? "↓ \(formatProcessSpeed(process.networkDownBytesPerSecond))"
                : "↑ \(formatProcessSpeed(process.networkUpBytesPerSecond))"
            return "\(other) · \(formatProcessMemory(process.memoryMB))"
        case .disk:
            let other = process.diskWriteBytesPerSecond > process.diskReadBytesPerSecond
                ? "R \(formatProcessSpeed(process.diskReadBytesPerSecond))"
                : "W \(formatProcessSpeed(process.diskWriteBytesPerSecond))"
            return "\(other) · CPU \(String(format: "%.1f", process.cpuPercent))%"
        case .power:
            return "CPU \(String(format: "%.1f", process.cpuPercent))%"
        }
    }

    private func formatProcessMemory(_ megabytes: Double) -> String {
        if megabytes >= 1_024 {
            return String(format: "%.1f GB", megabytes / 1_024)
        }
        return String(format: "%.0f MB", megabytes)
    }

    private func formatProcessSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1fM/s", bytesPerSecond / 1_048_576)
        }
        if bytesPerSecond >= 1_024 {
            return String(format: "%.0fK/s", bytesPerSecond / 1_024)
        }
        return String(format: "%.0fB/s", bytesPerSecond)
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

