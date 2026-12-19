import SwiftUI
import AppKit
import PurahCore
import UniformTypeIdentifiers

public struct HardwareVitalsPlugin: PurahPodPlugin {
    public nonisolated let manifest = PurahPluginManifest(
        id: "vitals",
        displayName: "Vitals",
        systemIcon: "waveform.path.ecg",
        author: "Project Purah",
        version: "0.1.0",
        description: "Real-time hardware performance, memory, and power monitoring",
        defaultEdge: .left,
        preferredZone: .glance,
        ergonomicWeight: 35.0,
        minLengthRatio: 0.22,
        defaultColorHex: "#00E5A3",
        permissions: [.machTelemetry, .hardwareControl],
        supportsAlerts: true,
        alertStyle: .breathingBeacon
    )

    public let state: VitalsPluginState

    public init(state: VitalsPluginState = VitalsPluginState()) {
        self.state = state
    }

    public func railBarDescriptor(context: PurahPluginContext) -> PurahRailBarDescriptor {
        let metric = state.headerMetric
        let color = VitalsColorResolver.statusColor(
            for: metric,
            vitals: state.railMetrics,
            thresholds: state.thresholds
        )
        return .gauge(
            segments: [PurahGaugeSegment(
                id: metric.rawValue,
                ratio: state.railRatio(for: metric),
                color: color,
                isAlerting: state.isRailAlerting(for: metric)
            )],
            trackColor: color.opacity(0.25),
            minimumVisibleFill: 4.0
        )
    }

    public func makeDrawerView(context: PurahPluginContext) -> AnyView {
        AnyView(HardwareVitalsDrawerView(state: state, store: context.store))
    }

    public static func headerMetricActionId(for metric: VitalsMetricType) -> String {
        "metric:\(metric.rawValue)"
    }

    public static func headerTabActionId(for tab: VitalsDashboardTab) -> String {
        "tab:\(tab.rawValue)"
    }

    /// The reading the header reports, and which metric it reports.
    public func headerAccessory(context: PurahPluginContext) -> PurahHeaderAccessoryDescriptor? {
        PurahHeaderAccessoryDescriptor.menu(
            text: headerMetricValue,
            systemIcon: state.headerMetric.systemIcon,
            colorHex: headerAccentHex(),
            options: VitalsMetricType.allCases.map { metric in
                PurahHeaderMenuOption(
                    id: Self.headerMetricActionId(for: metric),
                    title: metric.displayName,
                    systemIcon: metric.systemIcon,
                    isSelected: state.headerMetric == metric
                )
            }
        )
    }

    public func headerTrailingItems(context: PurahPluginContext) -> [PurahHeaderTrailingItem] {
        // Navigation chrome follows the theme accent. The pod's dynamic accent
        // is its health colour (green/yellow/red), which is the rail gauge's
        // job; tinting the tabs and the metric pill with it made a healthy
        // Vitals header read green inside a blue Liquid drawer.
        let accentHex = headerAccentHex()
        return VitalsDashboardTab.allCases.map { tab in
            PurahHeaderTrailingItem.button(
                id: Self.headerTabActionId(for: tab),
                systemIcon: tab.icon,
                help: tab.title,
                colorHex: accentHex,
                isActive: state.dashboardTab == tab
            )
        }
    }

    /// The exact accent the drawer chrome uses. `palette.primaryAccent` follows
    /// `Color.accentColor` for system-semantic themes, which is close to but
    /// not always the variant accent the Vitals tiles are painted with.
    private func headerAccentHex() -> String? {
        let systemScheme: ColorScheme = NSApp?.effectiveAppearance
            .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let scheme = ThemeManager.shared.effectiveColorScheme(fallback: systemScheme)
        return ThemeManager.shared.surfaceTokens(for: scheme).primaryAccent.toHex()
    }

    public func onHeaderAction(actionId: String, context: PurahPluginContext) {
        if actionId.hasPrefix("metric:"),
           let metric = VitalsMetricType(rawValue: String(actionId.dropFirst("metric:".count))) {
            state.setHeaderMetric(metric)
        } else if actionId.hasPrefix("tab:"),
                  let tab = VitalsDashboardTab(rawValue: String(actionId.dropFirst("tab:".count))) {
            withAnimation(PurahMotionPolicy.tabSwitch) { state.dashboardTab = tab }
        } else if let tab = VitalsDashboardTab(rawValue: actionId) {
            withAnimation(PurahMotionPolicy.tabSwitch) { state.dashboardTab = tab }
        } else if let metric = VitalsMetricType(rawValue: actionId) {
            state.setHeaderMetric(metric)
        }
    }

    private var headerMetricValue: String {
        let metrics = state.metrics
        switch state.headerMetric {
        case .cpu:
            return String(format: "vitals.barCpu".localized, Int(metrics.cpuUsage * 100))
        case .gpu:
            return String(format: "vitals.pill.gpu".localized, Int(metrics.gpuUsage * 100))
        case .ram:
            return String(format: "vitals.pill.ram".localized, Int(metrics.memoryUsage * 100))
        case .power:
            return String(format: "vitals.pill.power".localized, metrics.batteryLevel)
        case .network:
            let megabytes = (metrics.networkDownSpeed + metrics.networkUpSpeed) / 1_048_576.0
            return String(format: "vitals.pill.network".localized,
                          megabytes >= 10 ? String(format: "%.0f", megabytes) : String(format: "%.1f", megabytes))
        case .disk:
            let used = metrics.diskTotalGB > 0
                ? (metrics.diskTotalGB - metrics.diskFreeGB) / metrics.diskTotalGB * 100
                : 0
            return String(format: "vitals.pill.disk".localized, Int(used))
        }
    }

    public func makeSettingsView(store: PurahWorkspaceStore) -> AnyView? {
        AnyView(VitalsPluginSettingsView(state: state, store: store))
    }

    public func onMount(store: PurahWorkspaceStore) {
        state.mount(store: store)
    }

    public func onUnmount(store: PurahWorkspaceStore) {
        state.unmount(store: store)
    }

    // MARK: - Cross-Pod Handoff Payloads

    /// Builds a structured system telemetry summary suitable for AI diagnosis,
    /// Notes logging, or Clipboard copy.
    public static func systemSummaryPayload(metrics: HardwareVitalsInfo) -> PurahHandoffPayload {
        let cpuPct = Int((metrics.cpuUsage * 100).rounded())
        let gpuPct = Int((metrics.gpuUsage * 100).rounded())
        let memPct = Int((metrics.memoryUsage * 100).rounded())
        let diskUsedGB = max(metrics.diskTotalGB - metrics.diskFreeGB, 0)
        let downMBs = metrics.networkDownSpeed / 1_048_576.0
        let upMBs = metrics.networkUpSpeed / 1_048_576.0

        var lines: [String] = []
        let header = metrics.chipModelName.isEmpty ? "System Vitals Summary" : "System Vitals Summary (\(metrics.chipModelName))"
        lines.append(header)
        lines.append(String(format: "CPU: %d%% (Load %.2f / %.2f / %.2f)", cpuPct, metrics.loadAverage1m, metrics.loadAverage5m, metrics.loadAverage15m))
        lines.append(String(format: "GPU: %d%%", gpuPct))
        lines.append(String(format: "Memory: %d%% (%.1f / %.1f GB, pressure: %@)", memPct, metrics.memoryUsedGB, metrics.memoryTotalGB, metrics.memoryPressureLevel))
        lines.append(String(format: "Disk: %.1f / %.1f GB used (%.1f GB free)", diskUsedGB, metrics.diskTotalGB, metrics.diskFreeGB))
        lines.append(String(format: "Network: ↓ %.2f MB/s · ↑ %.2f MB/s", downMBs, upMBs))
        if metrics.batteryIsPresent {
            let chargingSuffix = metrics.isCharging ? "Charging" : metrics.powerSource
            lines.append("Power: \(metrics.batteryLevel)% (\(chargingSuffix), \(String(format: "%.1f W", metrics.powerSystemWatts)))")
        } else if metrics.powerSystemWatts > 0 {
            lines.append(String(format: "Power: %.1f W (%@)", metrics.powerSystemWatts, metrics.powerSource))
        }
        if !metrics.thermalStateLabel.isEmpty {
            lines.append("Thermal: \(metrics.thermalStateLabel)")
        }
        if !metrics.topProcesses.isEmpty {
            lines.append("")
            lines.append("Top Processes:")
            for proc in metrics.topProcesses.prefix(5) {
                lines.append(
                    String(
                        format: "- %@ (PID %d): CPU %.1f%%, RAM %.0f MB",
                        proc.name,
                        proc.id,
                        proc.cpuPercent,
                        proc.memoryMB
                    )
                )
            }
        }

        return PurahHandoffPayload(
            kind: .text,
            text: lines.joined(separator: "\n"),
            title: header,
            sourcePluginId: "vitals"
        )
    }

    /// Builds a structured process summary suitable for AI diagnosis, Notes,
    /// Clipboard, or Terminal follow-up.
    public static func processSummaryPayload(process: ProcessInfoItem) -> PurahHandoffPayload {
        var lines: [String] = [
            "\(process.name) (PID \(process.id))",
            String(format: "CPU: %.1f%%", process.cpuPercent),
            String(format: "Memory: %.1f MB (%.1f%%)", process.memoryMB, process.memoryPercent)
        ]
        if process.energyWatts > 0 {
            lines.append(String(format: "Power: %.2f W", process.energyWatts))
        }
        if process.networkDownBytesPerSecond > 0 || process.networkUpBytesPerSecond > 0 {
            lines.append(
                String(
                    format: "Network: ↓ %.1f KB/s · ↑ %.1f KB/s",
                    process.networkDownBytesPerSecond / 1024.0,
                    process.networkUpBytesPerSecond / 1024.0
                )
            )
        }
        if process.diskReadBytesPerSecond > 0 || process.diskWriteBytesPerSecond > 0 {
            lines.append(
                String(
                    format: "Disk: R %.1f KB/s · W %.1f KB/s",
                    process.diskReadBytesPerSecond / 1024.0,
                    process.diskWriteBytesPerSecond / 1024.0
                )
            )
        }
        return PurahHandoffPayload(
            kind: .text,
            text: lines.joined(separator: "\n"),
            title: "\(process.name) (PID \(process.id))",
            sourcePluginId: "vitals"
        )
    }

    public func dynamicAccentColor(store: PurahWorkspaceStore?) -> Color? {
        let thresholds = store?._vitalsThresholds ?? state.thresholds
        return VitalsColorResolver.overallVitalsColor(
            vitals: state.railMetrics,
            thresholds: thresholds
        )
    }

    public var supportedDrawerModes: Set<PurahDrawerMode> { [.composite, .stepped] }

    public var decomposedPolicy: PurahDecomposedPolicy {
        PurahDecomposedPolicy(
            // Just the user's ceiling — not `min(ceiling, enabledCount)`.
            //
            // Folding the enabled count in here made the rail's admission check
            // unsatisfiable: `canEnableSubItem` asks whether
            // `subItemCount < maxRailItems`, and both sides became the same
            // number once every slot was full. With two metrics enabled the
            // limit read 2, so enabling a third was refused — the rail was
            // permanently stuck at two chips however high the slider went.
            // How many chips the rail actually renders is a layout question the
            // decomposition already answers by clipping to the enabled list.
            maxRailItems: state.maxRailMetrics,
            minChipHeight: 56.0,
            maxChipHeight: 185.0,
            spacing: 2.5,
            overflowStrategy: .truncate
        )
    }

    public func decomposedPolicy(store: PurahWorkspaceStore) -> PurahDecomposedPolicy {
        decomposedPolicy
    }

    public func minimumDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        if !isDecomposed(store: store) {
            // Composite floor sits below the preferred height on purpose: with
            // min == preferred the drawer never expanded on hover and the
            // compact tier was unreachable (AGENTS.md §5.1 wants >= 120pt).
            return 140.0
        }
        return decomposedPolicy.calculateMinimumHeight(activeCount: state.enabledMetrics.count)
    }

    public func preferredDrawerHeight(store: PurahWorkspaceStore) -> CGFloat {
        max(minimumDrawerHeight(store: store), 300.0)
    }

    public var usesAdaptiveTelemetryColor: Bool { true }

    public func adaptiveDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? {
        400.0
    }

    public func drawerWidthBounds(store: PurahWorkspaceStore) -> PurahDrawerWidthBounds? {
        PurahDrawerWidthBounds(minimum: 360.0, maximum: 520.0)
    }

    public func hasPinnedChild(store: PurahWorkspaceStore) -> Bool {
        let metrics = !store._vitalsEnabledMetrics.isEmpty ? store._vitalsEnabledMetrics : state.enabledMetrics
        return metrics.contains { store.isItemPinned(id: "vitals-\($0.rawValue)") }
    }

    public func ownsSubItemId(_ itemId: String, store: PurahWorkspaceStore) -> Bool {
        itemId.hasPrefix("vitals-")
    }

    public var isDecomposed: Bool {
        state.isDecomposed
    }

    public func setDecomposed(_ decomposed: Bool, store: PurahWorkspaceStore) {
        state.isDecomposed = decomposed
        state.save()
        store._isVitalsDecomposed = decomposed
        if decomposed { store.ensurePodFitsDecomposedChips(podId: manifest.id) }
        state.refreshRailPowerVisibility()
    }

    public func isDecomposed(store: PurahWorkspaceStore) -> Bool {
        if store.isInSharedMajorPod(podId: manifest.id) { return false }
        return state.isDecomposed && store._isVitalsDecomposed
    }

    public var subItemCount: Int {
        state.isDecomposed ? state.enabledMetrics.count : 0
    }

    // MARK: - Open Plugin <-> AI Capability Bridge

    public func provideAIContext(store: PurahWorkspaceStore) -> PurahAIContextContribution? {
        let metrics = HardwareVitalsService.shared.metrics
        return PurahAIContextContribution(
            podId: manifest.id,
            displayTitle: "System vitals",
            summary: "CPU \(Int(metrics.cpuUsage * 100))%, RAM \(Int(metrics.memoryUsage * 100))%",
            items: [
                "CPU \(Int(metrics.cpuUsage * 100))%, memory \(Int(metrics.memoryUsage * 100))% (\(String(format: "%.1f", metrics.memoryUsedGB)) of \(String(format: "%.1f", metrics.memoryTotalGB)) GB)",
                "Disk free \(String(format: "%.1f", metrics.diskFreeGB)) GB of \(String(format: "%.1f", metrics.diskTotalGB)) GB",
                "Battery \(metrics.batteryLevel)% \(metrics.isCharging ? "charging" : metrics.powerSource)"
            ]
        )
    }

    public var subItemTitles: [String] {
        state.isDecomposed ? state.enabledMetrics.map(\.shortName) : []
    }

    public func subItemCount(store: PurahWorkspaceStore) -> Int {
        let isDecomp = isDecomposed(store: store)
        guard isDecomp else { return 0 }
        let metrics = !store._vitalsEnabledMetrics.isEmpty ? store._vitalsEnabledMetrics : state.enabledMetrics
        return metrics.count
    }

    public func subItemId(at index: Int, store: PurahWorkspaceStore) -> String? {
        let isDecomp = isDecomposed(store: store)
        guard isDecomp else { return nil }
        let metrics = !store._vitalsEnabledMetrics.isEmpty ? store._vitalsEnabledMetrics : state.enabledMetrics
        guard metrics.indices.contains(index) else { return nil }
        return "vitals-\(metrics[index].rawValue)"
    }

    public func subItemTitle(at index: Int, store: PurahWorkspaceStore) -> String? {
        let isDecomp = isDecomposed(store: store)
        guard isDecomp else { return nil }
        let metrics = !store._vitalsEnabledMetrics.isEmpty ? store._vitalsEnabledMetrics : state.enabledMetrics
        guard metrics.indices.contains(index) else { return nil }
        return metrics[index].shortName
    }

    public func dynamicBarColor(context: PurahPluginContext) -> Color? {
        VitalsColorResolver.overallVitalsColor(
            vitals: state.metrics,
            thresholds: state.thresholds
        )
    }

    public func steppedItems(context: PurahPluginContext) -> [PurahPluginSubItem] {
        let metrics = state.metrics
        return state.enabledMetrics.map { metric in
            // One reading, one colour: the chip asks the same resolver the
            // drawer's bands use, so the Disk chip and the Disk band cannot
            // disagree. Identity hue while healthy, alarm hue above a
            // threshold.
            let color = VitalsColorResolver.color(
                for: metric,
                vitals: metrics,
                thresholds: state.thresholds
            )
            let isAlerting = state.isAlerting(for: metric)
            return PurahPluginSubItem(
                id: "vitals-\(metric.rawValue)",
                title: Self.chipTitle(for: metric),
                subtitle: Self.subtitleText(for: metric, metrics: metrics),
                systemIcon: metric.systemIcon,
                // No badge: a state that matters is the row's colour, and a
                // free-space pill beside a used/total line is the same
                // sentence twice.
                badge: nil,
                state: isAlerting ? .alerting : .normal,
                gaugeRatio: state.ratio(for: metric),
                gaugeStyle: .solid,
                gaugeValue: Self.chipValueText(for: metric, metrics: metrics),
                showsRowFill: true,
                tintColorHex: color.toHex(),
                isPinned: context.isItemPinned("vitals-\(metric.rawValue)")
            )
        }
    }

    /// The row's trailing number. Most metrics are the ratio itself; the
    /// network is a rate, so it prints bytes per second rather than a share.
    static func chipValueText(for metric: VitalsMetricType, metrics: HardwareVitalsInfo) -> String {
        switch metric {
        case .cpu: return "\(Int(metrics.cpuUsage * 100))%"
        case .gpu: return "\(Int(metrics.gpuUsage * 100))%"
        case .ram: return "\(Int(metrics.memoryUsage * 100))%"
        case .disk:
            let used = max(metrics.diskTotalGB - metrics.diskFreeGB, 0)
            let ratio = metrics.diskTotalGB > 0 ? used / metrics.diskTotalGB : 0
            return "\(Int((ratio * 100).rounded()))%"
        case .network: return rateText(metrics.networkDownSpeed)
        case .power: return "\(metrics.batteryLevel)%"
        }
    }

    /// The chip's name, not the rail's abbreviation: four letters at the
    /// chip's 10.5pt fit, so the name can keep its fixed width and never
    /// truncate to "DI…".
    static func chipTitle(for metric: VitalsMetricType) -> String {
        switch metric {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .ram: return "RAM"
        case .power: return "Battery"
        case .network: return "Net"
        case .disk: return "Disk"
        }
    }

    /// The second line of a chip's row: the two or three numbers that make the
    /// badge meaningful, in the same order the drawer reports them.
    static func subtitleText(for metric: VitalsMetricType, metrics: HardwareVitalsInfo) -> String? {
        switch metric {
        case .cpu:
            return String(format: "vitals.cpuUsrSys".localized,
                          Int(metrics.cpuUserUsage * 100), Int(metrics.cpuSystemUsage * 100))
        case .gpu:
            // The thermal state is the badge when it is worth saying; this
            // line is the split the gauge cannot show.
            return String(
                format: "Rend %d%% · Tiler %d%%",
                Int(metrics.gpuRendererUsage * 100),
                Int(metrics.gpuTilerUsage * 100)
            )
        case .ram:
            return String(format: "%.1f / %.0f GB", metrics.memoryUsedGB, metrics.memoryTotalGB)
        case .power:
            let source = metrics.isCharging ? "CHG" : (metrics.powerSource == "AC Power" ? "AC" : "BAT")
            return String(format: "vitals.batteryHealth".localized, metrics.batteryHealthPercent)
                + " · " + String(format: "%.0f°C", metrics.batteryTemperatureCelsius)
                + " · " + source
        case .network:
            return "↓ " + Self.rateText(metrics.networkDownSpeed) + " · ↑ " + Self.rateText(metrics.networkUpSpeed)
        case .disk:
            return String(format: "%.0f / %.0f GB",
                          metrics.diskTotalGB - metrics.diskFreeGB, metrics.diskTotalGB)
        }
    }

    static func rateText(_ bytesPerSecond: Double) -> String {
        VitalsTelemetryFormatter.formatRate(bytesPerSecond, style: .compact)
    }

    /// The focused column band needs its header, plot and footer; below that
    /// the row's badge is the whole story and a squeezed band would overlap
    /// its own footer (especially with `5m`/`1h`/`24h` range footers).
    public func steppedDrawerMinimumBodyHeight(subItemId: String) -> CGFloat { 64.0 }

    /// One focused band needs the title/detail/value header, a 60-column plot
    /// and the range footer. At 300pt the content is ~270pt after the host's
    /// card insets, which fits all three without letting the header truncate.
    public func steppedDrawerWidth(store: PurahWorkspaceStore) -> CGFloat? { 300.0 }

    public func makeSteppedDrawerContent(subItemId: String, context: PurahPluginContext) -> AnyView? {
        let metricKey = subItemId.replacingOccurrences(of: "vitals-", with: "")
        guard let metric = VitalsMetricType(rawValue: metricKey) else { return nil }
        return AnyView(
            VitalsFocusedColumnBand(
                metric: metric,
                availableHeight: context.slotHeight,
                state: state
            )
        )
    }
}

// MARK: - Script Runway Plugin

public struct VitalsPluginSettingsView: View {
    public let state: VitalsPluginState
    public let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    public init(state: VitalsPluginState, store: PurahWorkspaceStore = PurahWorkspaceStore()) {
        self.state = state
        self.store = store
    }

    public init(store: PurahWorkspaceStore) {
        let pluginState = (PluginRegistry.shared.plugin(for: "vitals") as? HardwareVitalsPlugin)?.state ?? VitalsPluginState()
        self.init(state: pluginState, store: store)
    }

    public var body: some View {
        let vitals = state.metrics
        VStack(alignment: .leading, spacing: 14) {
            // Card 1: Stepped Rail Chips & Active Metrics
            PurahPluginSettingsCard(
                title: "Stepped Rail Chips & Active Metrics",
                subtitle: "Configure individual hardware monitor chips on the rail bezel",
                icon: "waveform.path.ecg",
                iconColor: tokens.successAccent
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    let isStacked = store.isInSharedMajorPod(podId: "vitals")

                    if !isStacked && state.isDecomposed {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("vitals.railSlotLimit".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                Spacer()
                                Text(String(format: "vitals.railSlotLimit.usage".localized, min(state.maxRailMetrics, state.enabledMetrics.count), state.enabledMetrics.count))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.primaryAccent)
                            }

                            Slider(
                                value: Binding(
                                    get: { Double(min(max(state.maxRailMetrics, 2), 4)) },
                                    set: {
                                        state.setMaxRailMetrics(Int($0))
                                        store.invalidateLayoutCache()
                                        store.onWindowsRebuildNeeded?()
                                    }
                                ),
                                in: 2.0...4.0,
                                step: 1.0
                            )
                            .accessibilityLabel("vitals.railSlotLimit".localized)

                            Text("vitals.railSlotLimit.desc".localized)
                                .font(.system(size: 9.5))
                                .foregroundColor(tokens.hudSecondaryInk)

                            let hiddenMetrics = max(state.enabledMetrics.count - min(state.maxRailMetrics, state.enabledMetrics.count), 0)
                            if hiddenMetrics > 0 {
                                HStack(spacing: 5) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 9))
                                    Text("\(hiddenMetrics) enabled metric\(hiddenMetrics == 1 ? "" : "s") hidden — raise the limit or disable metrics to show them.")
                                        .font(.system(size: 9.5, weight: .medium))
                                }
                                .foregroundColor(tokens.warningAccent)
                            }
                        }
                        .padding(9)
                        .background(tokens.hudPrimaryInk.opacity(0.025))
                        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                                .stroke(palette.borderColor.opacity(0.15), lineWidth: 0.8)
                        )

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("vitals.visibleSubMetrics".localized)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Spacer()
                                Text(String(format: "vitals.activeCount".localized, state.enabledMetrics.count))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.primaryAccent)
                            }

                            let columns = [
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8),
                                GridItem(.flexible(), spacing: 8)
                            ]

                            LazyVGrid(columns: columns, spacing: 8) {
                                ForEach(VitalsMetricType.allCases) { metric in
                                    let isIncluded = state.enabledMetrics.contains(metric)
                                    Button {
                                        withAnimation(PurahMotionPolicy.confirm) {
                                            if isIncluded {
                                                if state.enabledMetrics.count > 1 {
                                                    state.enabledMetrics.removeAll { $0 == metric }
                                                }
                                            } else {
                                                // Rail slot admission: reject when
                                                // every slot is already occupied.
                                                guard store.canEnableSubItem(for: "vitals") else { return }
                                                state.enabledMetrics.append(metric)
                                            }
                                            state.save()
                                            store._vitalsEnabledMetrics = state.enabledMetrics
                                            state.refreshRailPowerVisibility()
                                            store.savePersistentState()
                                        }
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            HStack {
                                                Image(systemName: metric.systemIcon)
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundColor(isIncluded ? palette.primaryAccent : .secondary)
                                                Spacer()
                                                Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundColor(isIncluded ? palette.primaryAccent : palette.borderColor.opacity(0.4))
                                            }

                                            Text(metric.displayName)
                                                .font(.system(size: 10, weight: isIncluded ? .bold : .medium, design: .rounded))
                                                .foregroundColor(isIncluded ? .primary : .secondary)
                                                .lineLimit(1)
                                        }
                                        .padding(8)
                                        .background(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                                .fill(isIncluded ? palette.primaryAccent.opacity(0.12) : tokens.hudPrimaryInk.opacity(0.03))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                                .stroke(isIncluded ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: isIncluded ? 1.4 : 0.8)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }

            PurahPluginSettingsCard(
                title: "vitals.sampling.title".localized,
                subtitle: "vitals.sampling.caption".localized,
                icon: "timer",
                iconColor: tokens.primaryAccent
            ) {
                HStack(spacing: 8) {
                    ForEach(VitalsPluginState.samplingIntervalOptions, id: \.self) { seconds in
                        let isSelected = state.samplingIntervalSeconds == seconds
                        Button {
                            withAnimation(PurahMotionPolicy.confirm) {
                                state.setSamplingInterval(seconds)
                                state.restartMonitoring(
                                    interval: TimeInterval(seconds)
                                )
                            }
                        } label: {
                            Text(String(format: "vitals.sampling.seconds".localized, seconds))
                                .font(.system(
                                    size: 11,
                                    weight: isSelected ? .bold : .medium,
                                    design: .monospaced
                                ))
                                .foregroundColor(isSelected ? palette.primaryAccent : .secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                        .fill(
                                            isSelected
                                                ? palette.primaryAccent.opacity(0.14)
                                                : tokens.hudPrimaryInk.opacity(0.03)
                                        )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                        .stroke(
                                            isSelected
                                                ? palette.primaryAccent
                                                : palette.borderColor.opacity(0.2),
                                            lineWidth: isSelected ? 1.4 : 0.8
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            String(format: "vitals.sampling.seconds".localized, seconds)
                        )
                    }
                }
            }

            let hwService = HardwareControlService.shared
            let hwAuthorized = PermissionManager.shared.status(for: .hardwareControl) == .authorized
            PurahPluginSettingsCard(
                title: "vitals.settings.hardwareControl.title".localized,
                subtitle: hwService.supportsChargeControl
                    ? "vitals.settings.hardwareControl.subtitle".localized
                    : "vitals.settings.hardwareControl.subtitle.fanOnly".localized,
                icon: "fanblades.fill",
                iconColor: tokens.primaryAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    if !hwAuthorized {
                        HStack(spacing: 8) {
                            Image(systemName: "lock.shield")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(tokens.warningAccent)
                            Text("vitals.settings.hardwareControl.requiresPermission".localized)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Button {
                                store.openPermissionsSettings()
                            } label: {
                                Text("vitals.settings.hardwareControl.openPermissions".localized)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundColor(palette.primaryAccent)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .fill(palette.primaryAccent.opacity(0.12))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                            .stroke(palette.primaryAccent.opacity(0.35), lineWidth: 0.8)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(tokens.warningAccent.opacity(0.08))
                        )
                    }

                    if let lastError = hwService.status.lastError, !lastError.isEmpty {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(tokens.dangerAccent)
                                .padding(.top, 1)
                            Text(lastError)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(tokens.dangerAccent)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .fill(tokens.dangerAccent.opacity(0.08))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.dangerAccent.opacity(0.28), lineWidth: 0.8)
                        )
                    }

                    if hwService.supportsChargeControl {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("vitals.settings.hardwareControl.chargeLimit".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            HStack(spacing: 6) {
                                let effectiveMode = hwService.effectiveChargeMode(
                                    fallbackHardwareLimit: vitals.hardwareChargeLimitPercent
                                )
                                let chargeOptions: [(String, SMCChargeControlMode)] = [
                                    ("100%", .systemDefault),
                                    ("70%", .chargeLimit(percent: 70)),
                                    ("80%", .chargeLimit(percent: 80)),
                                    ("90%", .chargeLimit(percent: 90)),
                                    ("vitals.power.discharge.short80".localized, .forceDischarge(targetPercent: 80))
                                ]
                                ForEach(chargeOptions, id: \.0) { label, mode in
                                    let selected = effectiveMode == mode
                                    Button {
                                        Task { @MainActor in
                                            let permissions = PermissionManager.shared
                                            if permissions.status(for: .hardwareControl) != .authorized {
                                                let granted = await permissions.requestAccess(for: .hardwareControl)
                                                if !granted {
                                                    store.openPermissionsSettings()
                                                    return
                                                }
                                            }
                                            _ = await hwService.setChargeMode(mode)
                                        }
                                    } label: {
                                        Text(label)
                                            .font(.system(size: 10, weight: selected ? .bold : .medium, design: .monospaced))
                                            .foregroundColor(selected ? palette.primaryAccent : .secondary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 5)
                                            .background(
                                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                    .fill(selected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                    .stroke(selected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: selected ? 1.2 : 0.8)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .opacity(hwAuthorized || selected ? 1.0 : 0.75)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("vitals.settings.hardwareControl.fanSpeed".localized)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                        HStack(spacing: 6) {
                            let fanOptions: [(String, SMCFanControlMode)] = [
                                ("vitals.fan.auto".localized, .auto),
                                ("vitals.fan.silent".localized, .presetSilent),
                                ("50%", .manual(ratio: 0.5)),
                                ("vitals.fan.cool".localized, .presetCool),
                                ("vitals.fan.max".localized, .presetMax)
                            ]
                            ForEach(fanOptions, id: \.0) { label, mode in
                                let selected = hwAuthorized && hwService.status.fanMode == mode
                                Button {
                                    Task { @MainActor in
                                        _ = await hwService.setFanMode(mode)
                                    }
                                } label: {
                                    Text(label)
                                        .font(.system(size: 10, weight: selected ? .bold : .medium, design: .monospaced))
                                        .foregroundColor(selected ? palette.primaryAccent : .secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .fill(selected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .stroke(selected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: selected ? 1.2 : 0.8)
                                        )
                                }
                                .buttonStyle(.plain)
                                .disabled(!hwAuthorized)
                                .opacity(hwAuthorized ? 1.0 : 0.5)
                            }
                        }
                    }
                }
            }

            PurahPluginSettingsCard(
                title: "vitals.settings.chargeReminder.title".localized,
                subtitle: "vitals.settings.chargeReminder.subtitle".localized,
                icon: "bell.badge",
                iconColor: tokens.successAccent
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("vitals.settings.chargeReminder.upper".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            Spacer()
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { state.batteryAlertConfig.isUpperEnabled },
                                    set: { enabled in
                                        var updated = state.batteryAlertConfig
                                        updated.isUpperEnabled = enabled
                                        state.setBatteryAlertConfig(updated)
                                        store._vitalsBatteryAlertConfig = updated
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .accessibilityLabel("vitals.settings.chargeReminder.upper".localized)
                        }

                        HStack(spacing: 6) {
                            ForEach(BatteryChargeAlertConfig.upperPresets, id: \.self) { percent in
                                let selected = state.batteryAlertConfig.isUpperEnabled
                                    && state.batteryAlertConfig.upperPercent == percent
                                Button {
                                    var updated = state.batteryAlertConfig
                                    updated.isUpperEnabled = true
                                    updated.upperPercent = percent
                                    state.setBatteryAlertConfig(updated)
                                    store._vitalsBatteryAlertConfig = updated
                                } label: {
                                    Text("\(percent)%")
                                        .font(.system(size: 10, weight: selected ? .bold : .medium, design: .monospaced))
                                        .foregroundColor(selected ? palette.primaryAccent : .secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .fill(selected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .stroke(selected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: selected ? 1.2 : 0.8)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("vitals.settings.chargeReminder.lower".localized)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                            Spacer()
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { state.batteryAlertConfig.isLowerEnabled },
                                    set: { enabled in
                                        var updated = state.batteryAlertConfig
                                        updated.isLowerEnabled = enabled
                                        state.setBatteryAlertConfig(updated)
                                        store._vitalsBatteryAlertConfig = updated
                                    }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .accessibilityLabel("vitals.settings.chargeReminder.lower".localized)
                        }

                        HStack(spacing: 6) {
                            ForEach(BatteryChargeAlertConfig.lowerPresets, id: \.self) { percent in
                                let selected = state.batteryAlertConfig.isLowerEnabled
                                    && state.batteryAlertConfig.lowerPercent == percent
                                Button {
                                    var updated = state.batteryAlertConfig
                                    updated.isLowerEnabled = true
                                    updated.lowerPercent = percent
                                    state.setBatteryAlertConfig(updated)
                                    store._vitalsBatteryAlertConfig = updated
                                } label: {
                                    Text("\(percent)%")
                                        .font(.system(size: 10, weight: selected ? .bold : .medium, design: .monospaced))
                                        .foregroundColor(selected ? palette.primaryAccent : .secondary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .fill(selected ? palette.primaryAccent.opacity(0.14) : tokens.hudPrimaryInk.opacity(0.03))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                                .stroke(selected ? palette.primaryAccent : palette.borderColor.opacity(0.2), lineWidth: selected ? 1.2 : 0.8)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Card 2: Dynamic Telemetry Color Thresholds
            PurahPluginSettingsCard(
                title: "Dynamic Telemetry Color Thresholds",
                subtitle: "Real-time green / amber / red boundary calibration",
                icon: "slider.horizontal.3",
                iconColor: tokens.warningAccent,
                trailing: Button {
                    withAnimation(PurahMotionPolicy.confirm) {
                        state.resetThresholds()
                        store._vitalsThresholds = state.thresholds
                        store.savePersistentState()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9, weight: .semibold))
                        Text("vitals.resetDefaults".localized)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tokens.hudPrimaryInk.opacity(0.05))
                    .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                            .stroke(palette.borderColor.opacity(0.3), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    // Visual 3-color legend/preview bar
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("vitals.colorProgression".localized)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                            Spacer()
                            Text("0% → \(Int(state.thresholds.cpuWarning * 100))% → \(Int(state.thresholds.cpuDanger * 100))% → 100%")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }

                        GeometryReader { geo in
                            let totalWidth = geo.size.width
                            let warnRatio = max(min(CGFloat(state.thresholds.cpuWarning), 1.0), 0.0)
                            let dangerRatio = max(min(CGFloat(state.thresholds.cpuDanger), 1.0), warnRatio)
                            let wGreen = warnRatio * totalWidth
                            let wAmber = max((dangerRatio - warnRatio) * totalWidth, 0)
                            let wRed = max(totalWidth - wGreen - wAmber, 0)

                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(VitalsColorResolver.healthyGreen)
                                    .frame(width: wGreen)
                                Rectangle()
                                    .fill(VitalsColorResolver.warningYellow)
                                    .frame(width: wAmber)
                                Rectangle()
                                    .fill(VitalsColorResolver.dangerRed)
                                    .frame(width: wRed)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius)))
                        }
                        .frame(height: 10)

                        HStack {
                            HStack(spacing: 4) {
                                Circle().fill(VitalsColorResolver.healthyGreen).frame(width: 8, height: 8)
                                Text(String(format: "vitals.threshold.green".localized, Int(state.thresholds.cpuWarning * 100)))
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            HStack(spacing: 4) {
                                Circle().fill(VitalsColorResolver.warningYellow).frame(width: 8, height: 8)
                                Text(String(format: "vitals.threshold.amber".localized, Int(state.thresholds.cpuWarning * 100), Int(state.thresholds.cpuDanger * 100)))
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Spacer()
                            HStack(spacing: 4) {
                                Circle().fill(VitalsColorResolver.dangerRed).frame(width: 8, height: 8)
                                Text(String(format: "vitals.threshold.red".localized, Int(state.thresholds.cpuDanger * 100)))
                                    .font(.system(size: 9.5))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                        }
                    }
                    .padding(10)
                    .background(tokens.hudPrimaryInk.opacity(0.03))
                    .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                            .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
                    )

                    // Sliders in styled sub-cards
                    VStack(spacing: 8) {
                        thresholdRow(
                            title: "CPU Load",
                            warningLabel: "\(Int(state.thresholds.cpuWarning * 100))%",
                            warningValue: percentageBinding(for: \.cpuWarning, cappedBy: \.cpuDanger, isWarning: true),
                            warningRange: 10...90,
                            dangerLabel: "\(Int(state.thresholds.cpuDanger * 100))%",
                            dangerValue: percentageBinding(for: \.cpuDanger, cappedBy: \.cpuWarning, isWarning: false),
                            dangerRange: 50...99
                        )

                        thresholdRow(
                            title: "GPU Activity",
                            warningLabel: "\(Int(state.thresholds.gpuWarning * 100))%",
                            warningValue: percentageBinding(for: \.gpuWarning, cappedBy: \.gpuDanger, isWarning: true),
                            warningRange: 10...90,
                            dangerLabel: "\(Int(state.thresholds.gpuDanger * 100))%",
                            dangerValue: percentageBinding(for: \.gpuDanger, cappedBy: \.gpuWarning, isWarning: false),
                            dangerRange: 50...99
                        )

                        thresholdRow(
                            title: "Memory (RAM)",
                            warningLabel: "\(Int(state.thresholds.ramWarning * 100))%",
                            warningValue: percentageBinding(for: \.ramWarning, cappedBy: \.ramDanger, isWarning: true),
                            warningRange: 20...90,
                            dangerLabel: "\(Int(state.thresholds.ramDanger * 100))%",
                            dangerValue: percentageBinding(for: \.ramDanger, cappedBy: \.ramWarning, isWarning: false),
                            dangerRange: 60...99
                        )

                        // Battery Low Warning %
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("vitals.batteryLowWarning".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                Spacer()
                                Text("\(Int(state.thresholds.batteryLow * 100))%")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(VitalsColorResolver.warningYellow)
                            }

                            HStack(spacing: 8) {
                                Text("vitals.level".localized)
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .frame(width: 32, alignment: .leading)
                                Slider(
                                    value: Binding(
                                        get: { state.thresholds.batteryLow * 100.0 },
                                        set: {
                                            state.thresholds.batteryLow = $0 / 100.0
                                            state.save()
                                            store._vitalsThresholds.batteryLow = state.thresholds.batteryLow
                                            store.savePersistentState()
                                        }
                                    ),
                                    in: 5...50,
                                    step: 1
                                )
                                .accessibilityLabel("vitals.batteryLowWarning".localized)
                            }
                        }
                        .padding(9)
                        .background(tokens.hudPrimaryInk.opacity(0.025))
                        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                                .stroke(palette.borderColor.opacity(0.15), lineWidth: 0.8)
                        )

                        // Network Warning MB/s
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("vitals.networkThroughput".localized)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                Spacer()
                                Text(String(format: "vitals.networkWarnMB".localized, Int(state.thresholds.networkWarningMB)))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(VitalsColorResolver.warningYellow)
                                Text("•")
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                Text(String(format: "vitals.networkDangerMB".localized, Int(state.thresholds.networkDangerMB)))
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(VitalsColorResolver.dangerRed)
                            }

                            HStack(spacing: 8) {
                                Text("vitals.warn".localized)
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .frame(width: 32, alignment: .leading)
                                Slider(
                                    value: Binding(
                                        get: { state.thresholds.networkWarningMB },
                                        set: {
                                            state.thresholds.networkWarningMB = min($0, state.thresholds.networkDangerMB - 1.0)
                                            state.save()
                                            store._vitalsThresholds.networkWarningMB = state.thresholds.networkWarningMB
                                            store.savePersistentState()
                                        }
                                    ),
                                    in: 1...100,
                                    step: 1
                                )
                                .accessibilityLabel("vitals.warnValue".localized)

                                Text("vitals.danger".localized)
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .frame(width: 42, alignment: .leading)
                                Slider(
                                    value: Binding(
                                        get: { state.thresholds.networkDangerMB },
                                        set: {
                                            state.thresholds.networkDangerMB = max($0, state.thresholds.networkWarningMB + 1.0)
                                            state.save()
                                            store._vitalsThresholds.networkDangerMB = state.thresholds.networkDangerMB
                                            store.savePersistentState()
                                        }
                                    ),
                                    in: 10...200,
                                    step: 1
                                )
                                .accessibilityLabel("vitals.dangerValue".localized)
                            }
                        }
                        .padding(9)
                        .background(tokens.hudPrimaryInk.opacity(0.025))
                        .cornerRadius(CGFloat(tokens.geometry.cardRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius))
                                .stroke(palette.borderColor.opacity(0.15), lineWidth: 0.8)
                        )
                    }

                    // Live stats footer row
                    HStack(spacing: 10) {
                        Text(String(format: "vitals.barCpuLabel".localized, Int(vitals.cpuUsage * 100)))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                        Text(String(format: "vitals.barRamLabel".localized, Int(vitals.memoryUsage * 100)))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                        Text(String(format: "vitals.barDiskFree".localized, Int(vitals.diskFreeGB)))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                        Spacer()
                        Button {
                            state.refreshMetrics(includeProcesses: false)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 9))
                                Text("vitals.refresh".localized)
                                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                            }
                            .foregroundColor(palette.primaryAccent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(palette.primaryAccent.opacity(0.08))
                            .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                            .overlay(
                                RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius))
                                    .stroke(palette.primaryAccent.opacity(0.25), lineWidth: 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.top, 4)
                }
            }
        }
        .task {
            if HardwareControlService.shared.registrationStatus == .enabled {
                _ = await HardwareControlService.shared.refreshHelperStatus()
            }
        }
    }

    private func percentageBinding(
        for keyPath: WritableKeyPath<VitalsColorThresholds, Double>,
        cappedBy limitKeyPath: KeyPath<VitalsColorThresholds, Double>,
        isWarning: Bool
    ) -> Binding<Double> {
        Binding(
            get: { state.thresholds[keyPath: keyPath] * 100.0 },
            set: { newVal in
                let val = newVal / 100.0
                let limit = state.thresholds[keyPath: limitKeyPath]
                state.thresholds[keyPath: keyPath] = isWarning ? min(val, limit - 0.05) : max(val, limit + 0.05)
                state.save()
                store._vitalsThresholds[keyPath: keyPath] = state.thresholds[keyPath: keyPath]
                store.savePersistentState()
            }
        )
    }

    @ViewBuilder
    private func thresholdRow(
        title: String,
        warningLabel: String,
        warningValue: Binding<Double>,
        warningRange: ClosedRange<Double>,
        dangerLabel: String,
        dangerValue: Binding<Double>,
        dangerRange: ClosedRange<Double>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(String(format: "vitals.warnValue".localized, warningLabel))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(VitalsColorResolver.warningYellow)
                Text("•")
                    .font(.system(size: 10))
                    .foregroundColor(tokens.hudSecondaryInk)
                Text(String(format: "vitals.dangerValue".localized, dangerLabel))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(VitalsColorResolver.dangerRed)
            }

            HStack(spacing: 8) {
                Text("vitals.warn".localized)
                    .font(.system(size: 10))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 32, alignment: .leading)
                Slider(value: warningValue, in: warningRange, step: 1)
                .accessibilityLabel("vitals.warn".localized)

                Text("vitals.danger".localized)
                    .font(.system(size: 10))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 42, alignment: .leading)
                Slider(value: dangerValue, in: dangerRange, step: 1)
                .accessibilityLabel("vitals.danger".localized)
            }
        }
    }
}

