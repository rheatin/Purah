// Sources/PurahUI/DrawerPanels/Vitals/VitalsProcessTab.swift
import SwiftUI
import AppKit
import PurahCore

/// Processes tab of the Vitals drawer: the ranked list, its pause control and
/// the per-row formatting.
///
/// Split out of `HardwareVitalsDrawerView`; the instrumentation budget and
/// ranking rules live in `VitalsProcessListBudget` / `ProcessInspectorRanking`.

extension HardwareVitalsDrawerView {
    static let processSearchBarHeight: CGFloat = 26

    // MARK: - Tab: Processes
    func processesTabContent(
        metrics: HardwareVitalsInfo,
        availableHeight: CGFloat
    ) -> some View {
        let metric = state.processSortMetric
        let showsSearchBar = state.isProcessSearchPresented || !state.processSearchText.isEmpty
        let rawContentHeight = max(availableHeight - 14, 0)
        let contentHeight = max(
            rawContentHeight - (showsSearchBar ? (Self.processSearchBarHeight + 6) : 0),
            0
        )
        let baseProcesses = processesOverride ?? state.displayedProcesses(live: metrics.topProcesses)
        let processes = VitalsPluginState.filterProcesses(baseProcesses, query: state.processSearchText)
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

                    processListSearchToggleButton()
                    processListPauseButton(liveProcesses: metrics.topProcesses)
                }

                if showsSearchBar {
                    processSearchBar()
                }

                if visibleRows.isEmpty {
                    processEmptyState(
                        tint: tint,
                        isFiltered: !state.processSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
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

    func processListSearchToggleButton() -> some View {
        let isActive = state.isProcessSearchPresented || !state.processSearchText.isEmpty
        let activeTint = processAccent
        let helpText = "vitals.processes.search.help".localized
        return Button {
            if isActive {
                state.clearProcessSearch()
                isProcessSearchFocused = false
            } else {
                state.isProcessSearchPresented = true
                processSearchFocusNonce &+= 1
                isProcessSearchFocused = true
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 8.5, weight: .semibold))
                .foregroundColor(isActive ? activeTint : tokens.hudSecondaryInk)
                .frame(width: 20, height: Self.scopeControlHeight)
                .background(
                    RoundedRectangle(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        style: .continuous
                    )
                    .fill(
                        isActive
                            ? activeTint.opacity(PurahHeaderMetrics.selectedFill)
                            : tokens.hudPrimaryInk.opacity(0.06)
                    )
                )
                .overlay(
                    RoundedRectangle(
                        cornerRadius: CGFloat(tokens.geometry.controlRadius),
                        style: .continuous
                    )
                    .stroke(
                        isActive ? activeTint.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                        lineWidth: 0.5
                    )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.tactile)
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    func processSearchBar() -> some View {
        let queryBinding = Binding(
            get: { state.processSearchText },
            set: { state.processSearchText = $0 }
        )
        return HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
                .contentShape(Rectangle())
                .onTapGesture {
                    processSearchFocusNonce &+= 1
                    isProcessSearchFocused = true
                }

            TextField("vitals.processes.searchPlaceholder".localized, text: queryBinding)
                .textFieldStyle(.plain)
                .font(tokens.bodyFont(size: 10, weight: .regular))
                .foregroundColor(tokens.hudPrimaryInk)
                .focused($isProcessSearchFocused)
                .onExitCommand {
                    state.clearProcessSearch()
                    isProcessSearchFocused = false
                }

            if !state.processSearchText.isEmpty {
                Button {
                    state.processSearchText = ""
                    processSearchFocusNonce &+= 1
                    isProcessSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .buttonStyle(.plain)
                .help("help.clearSearch".localized)
                .accessibilityLabel("help.clearSearch".localized)
            }
        }
        .padding(.horizontal, 7)
        .frame(height: Self.processSearchBarHeight)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    processSearchFocusNonce &+= 1
                    isProcessSearchFocused = true
                }
        }
        .purahRecessedWell(
            cornerRadius: CGFloat(tokens.geometry.controlRadius),
            isFocused: isProcessSearchFocused
        )
        .purahAutoFocusTextField(trigger: processSearchFocusNonce)
    }

    func toggleProcessListPause(liveProcesses: [ProcessInfoItem]) {
        let current = processesOverride ?? liveProcesses
        state.toggleProcessListPause(currentProcesses: current)
        vitals.setProcessesTabVisible(!state.isProcessListPaused)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    func processSummaryText(count: Int, fontSize: CGFloat) -> some View {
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

    func processListPauseButton(liveProcesses: [ProcessInfoItem]) -> some View {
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

    func processEmptyState(tint: Color, isFiltered: Bool = false) -> some View {
        VStack(spacing: 6) {
            Image(systemName: isFiltered ? "magnifyingglass" : "checkmark.circle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint.opacity(0.7))
            Text((isFiltered ? "vitals.processes.noMatches" : "vitals.process.empty").localized)
                .font(tokens.bodyFont(size: 9, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)
            if isFiltered {
                Button {
                    state.processSearchText = ""
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                } label: {
                    Text("help.clearSearch".localized)
                        .font(tokens.bodyFont(size: 8.5, weight: .semibold))
                        .foregroundColor(tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(tint.opacity(0.14)))
                }
                .buttonStyle(.tactile)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    func processRows(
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
                } else {
                    if hoveredProcessID == proc.id {
                        hoveredProcessID = nil
                    }
                    state.disarmProcessKill(pid: proc.id)
                }
            }
        }
    }

    /// The flexible half of a tab: as many ranked rows as the leftover height
    /// really holds. The header names the sort, so "Process Inspector" plus a
    /// CPU/NET/PWR chip reads as "top processes by that metric".
    func processListSection(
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

    func processRow(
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
                .monospacedDigit()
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
                        .monospacedDigit()
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .help("\(proc.name) (PID \(proc.id)) · CPU \(String(format: "%.1f%%", proc.cpuPercent)) · RAM \(formatProcessMemory(proc.memoryMB))")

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
                    .monospacedDigit()
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(secondaryProcessValue(for: proc, metric: metric))
                    .font(.system(size: 7.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            if proc.id != 1 {
                let isArmed = state.armedKillProcessID == proc.id
                let killHelp = isArmed
                    ? UtilityPodCopy.text("vitals.processes.confirmKill", "Click again to terminate")
                    : "vitals.kill".localized
                Button {
                    if state.armOrConfirmProcessKill(pid: proc.id) {
                        vitals.killProcess(pid: proc.id)
                        if state.isProcessListPaused {
                            state.removeFrozenProcess(pid: proc.id)
                        }
                        store.onToast?(
                            UtilityPodCopy.format("vitals.processes.terminatedToast", "Terminated %@ (PID %d)", proc.name, proc.id),
                            "stop.circle"
                        )
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.levelChange)
                    } else {
                        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    }
                } label: {
                    Image(systemName: isArmed ? "exclamationmark.circle.fill" : "xmark.circle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(
                            isArmed || isHovered
                                ? palette.dangerAccent
                                : tokens.hudSecondaryInk.opacity(0.45)
                        )
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.tactile)
                .help(killHelp)
                .accessibilityLabel(killHelp)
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
        .purahContextMenu(store: store) {
            processRowContextMenuEntries(for: proc)
        }
    }

    func processRowContextMenuEntries(for proc: ProcessInfoItem) -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "proc-copy-\(proc.id)",
                title: "vitals.processes.context.copyNamePID".localized,
                systemImage: "doc.on.doc",
                showsCheckmark: false,
                action: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(proc.name) (PID \(proc.id))", forType: .string)
                    store.onToast?(
                        String(format: "vitals.processes.copiedToast".localized, proc.name, proc.id),
                        "doc.on.doc"
                    )
                }
            )),
            .item(PurahDropdownItem(
                id: "proc-reveal-\(proc.id)",
                title: "vitals.processes.context.revealInFinder".localized,
                systemImage: "folder",
                showsCheckmark: false,
                action: {
                    if let url = HardwareVitalsService.processExecutableURL(pid: proc.id) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } else {
                        store.onToast?("vitals.processes.revealFailed".localized, "exclamationmark.triangle")
                    }
                }
            ))
        ]

        let procPayload = HardwareVitalsPlugin.processSummaryPayload(process: proc)
        if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: procPayload, store: store) {
            entries.append(.separator("proc-handoff-\(proc.id)"))
            entries.append(sendTo)
        }

        if proc.id != 1 {
            entries.append(.separator("proc-signals-\(proc.id)"))
            entries.append(.item(PurahDropdownItem(
                id: "proc-sigterm-\(proc.id)",
                title: "vitals.processes.context.terminate".localized,
                systemImage: "stop.circle",
                showsCheckmark: false,
                action: {
                    state.disarmProcessKill(pid: proc.id)
                    vitals.terminateProcess(pid: proc.id)
                    if state.isProcessListPaused {
                        state.removeFrozenProcess(pid: proc.id)
                    }
                    store.onToast?(
                        UtilityPodCopy.format("vitals.processes.terminatedToast", "Terminated %@ (PID %d)", proc.name, proc.id),
                        "stop.circle"
                    )
                }
            )))
            entries.append(.item(PurahDropdownItem(
                id: "proc-sigkill-\(proc.id)",
                title: "vitals.processes.context.forceKill".localized,
                systemImage: "xmark.octagon",
                isDestructive: true,
                showsCheckmark: false,
                action: {
                    state.disarmProcessKill(pid: proc.id)
                    vitals.forceKillProcess(pid: proc.id)
                    if state.isProcessListPaused {
                        state.removeFrozenProcess(pid: proc.id)
                    }
                    store.onToast?(
                        UtilityPodCopy.format("vitals.processes.terminatedToast", "Terminated %@ (PID %d)", proc.name, proc.id),
                        "xmark.octagon"
                    )
                }
            )))
        }

        return entries
    }

    func processAlarmColor(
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
    var processAccent: Color {
        tokens.primaryAccent.adaptiveInk(for: colorScheme)
    }

    /// The second half of a down/up or read/write split, kept in the theme's
    /// secondary ink so the two directions stay legible without a third hue.
    var processSecondaryAccent: Color {
        tokens.hudSecondaryInk.adaptiveInk(for: colorScheme)
    }

    func processBarSplit(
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

    func primaryProcessValue(for process: ProcessInfoItem, metric: ProcessSortMetric) -> String {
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

    func secondaryProcessValue(for process: ProcessInfoItem, metric: ProcessSortMetric) -> String {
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

    func formatProcessMemory(_ megabytes: Double) -> String {
        if megabytes >= 1_024 {
            return String(format: "%.1f GB", megabytes / 1_024)
        }
        return String(format: "%.0f MB", megabytes)
    }

    func formatProcessSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.1fM/s", bytesPerSecond / 1_048_576)
        }
        if bytesPerSecond >= 1_024 {
            return String(format: "%.0fK/s", bytesPerSecond / 1_024)
        }
        return String(format: "%.0fB/s", bytesPerSecond)
    }
}
