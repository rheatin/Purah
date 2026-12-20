// Sources/PurahUI/DrawerPanels/Vitals/VitalsPowerTab.swift
import SwiftUI
import AppKit
import PurahCore

/// Power tab of the Vitals drawer: adapter, battery, and the flow ribbon.
///
/// Split out of `HardwareVitalsDrawerView` so the dashboard's own file stays
/// about tier routing; the tab's helpers move with it.

extension HardwareVitalsDrawerView {
    // MARK: - Tab: Power

    @ViewBuilder
    func powerTabContent(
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

    func batterySheet(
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
        let flowHeight = Self.powerFlowNaturalHeight(for: metrics)
        let naturalContent = Self.scopeControlHeight
            + Self.batteryBandNaturalHeight
            + Self.powerDetailNaturalHeight
            + Self.vitalsTileGap * 2
            + (showsFlow ? flowHeight + Self.vitalsTileGap : 0)
            + (capacity != nil ? Self.capacityBandNaturalHeight + Self.vitalsTileGap : 0)
        let split = VitalsTabLayout.split(
            available: availableHeight - 12,
            naturalContent: naturalContent
        )

        let instruments = VStack(spacing: Self.vitalsTileGap) {
            vitalsScopeRow(
                for: .power,
                tint: VitalsColorResolver.powerIdentity.adaptiveInk(for: colorScheme)
            )

            vitalsTile(tint: powerColor, clipsContent: false) {
                batteryBand(metrics: metrics, state: state, powerColor: powerColor)
                    .frame(height: Self.batteryBandNaturalHeight)
            }
            .zIndex(10)

            if showsFlow {
                vitalsTile(tint: powerColor) {
                    powerFlowBand(
                        metrics: metrics,
                        powerColor: powerColor
                    )
                    .frame(height: flowHeight)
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

    static let batteryBandNaturalHeight: CGFloat = 88
    static let capacityBandNaturalHeight: CGFloat = 62
    static let powerDetailNaturalHeight: CGFloat = 30

    static func hasPowerFlowFooter(_ metrics: HardwareVitalsInfo) -> Bool {
        let onAC = metrics.powerSource == "AC Power"
        return !onAC || metrics.powerSystemWatts > 0
    }

    static func powerFlowNaturalHeight(for metrics: HardwareVitalsInfo) -> CGFloat {
        hasPowerFlowFooter(metrics) ? 98 : 82
    }

    func keepAwakeDropdownPill(alignTrailing: Bool) -> some View {
        let awakeActive = keepAwakeService.isActive
        let awakeTint = tokens.warningAccent.adaptiveInk(for: colorScheme)

        return PurahDropdown(
            entries: keepAwakeEntries,
            presentation: .inline(expandsUpward: false, alignTrailing: alignTrailing),
            panelWidth: 164,
            panelMaxHeight: 180,
            triggerHeight: 18
        ) {
            HStack(spacing: 3) {
                Image(systemName: awakeActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(awakeActive ? awakeTint : tokens.hudSecondaryInk)
                Text(keepAwakeTriggerLabel)
                    .font(.system(size: 8, weight: awakeActive ? .bold : .medium, design: .monospaced))
                    .foregroundColor(awakeActive ? awakeTint : tokens.hudPrimaryInk.opacity(0.85))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .fill(
                    awakeActive
                        ? awakeTint.opacity(PurahHeaderMetrics.selectedFill)
                        : tokens.hudPrimaryInk.opacity(0.055)
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .stroke(
                    awakeActive ? awakeTint.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                    lineWidth: 0.5
                )
            )
        }
        .help("vitals.power.keepAwake.help".localized)
        .accessibilityLabel("vitals.power.keepAwake.help".localized)
    }

    func chargeControlDropdownPill(metrics: HardwareVitalsInfo, powerColor: Color) -> some View {
        let supportsHardwareChargeControl = hardwareControlService.supportsChargeControl
        let alertConfig = state.batteryAlertConfig
        let alertActive = alertConfig.isUpperEnabled || alertConfig.isLowerEnabled
        let effectiveMode: SMCChargeControlMode = supportsHardwareChargeControl
            ? hardwareControlService.effectiveChargeMode(
                fallbackHardwareLimit: metrics.hardwareChargeLimitPercent
            )
            : .systemDefault
        let hardwareActive = supportsHardwareChargeControl && effectiveMode.isCustomActive
        let isHighlighted = hardwareActive || alertActive
        let iconName: String = {
            if !supportsHardwareChargeControl {
                return alertActive ? "bell.badge.fill" : "bell"
            }
            if hardwareActive { return "bolt.shield.fill" }
            if alertActive { return "bell.badge.fill" }
            return "bolt.shield"
        }()
        let helpText = supportsHardwareChargeControl
            ? "vitals.power.chargeControl.help".localized
            : "vitals.settings.chargeReminder.subtitle".localized

        return PurahDropdown(
            entries: chargeControlEntries(
                for: effectiveMode,
                supportsHardwareChargeControl: supportsHardwareChargeControl
            ),
            presentation: .inline(expandsUpward: false, alignTrailing: true),
            panelWidth: 204,
            panelMaxHeight: 260,
            triggerHeight: 18
        ) {
            HStack(spacing: 3) {
                Image(systemName: iconName)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(isHighlighted ? powerColor : tokens.hudSecondaryInk)
                Text(
                    chargeControlTriggerLabel(
                        for: effectiveMode,
                        supportsHardwareChargeControl: supportsHardwareChargeControl
                    )
                )
                    .font(.system(size: 8, weight: isHighlighted ? .bold : .medium, design: .monospaced))
                    .foregroundColor(isHighlighted ? powerColor : tokens.hudPrimaryInk.opacity(0.85))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 5.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
            }
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .fill(
                    isHighlighted
                        ? powerColor.opacity(PurahHeaderMetrics.selectedFill)
                        : tokens.hudPrimaryInk.opacity(0.055)
                )
            )
            .overlay(
                RoundedRectangle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    style: .continuous
                )
                .stroke(
                    isHighlighted ? powerColor.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                    lineWidth: 0.5
                )
            )
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }

    private var keepAwakeTriggerLabel: String {
        switch keepAwakeService.mode {
        case .off:
            return "vitals.power.keepAwake".localized
        case .indefinite:
            return "vitals.power.keepAwake.activeIndefinite".localized
        case .timed(let minutes, _):
            let remaining = keepAwakeService.remainingSeconds(now: renderNow ?? Date())
                .map { max(Int(ceil(Double($0) / 60.0)), 1) } ?? minutes
            return String(format: "vitals.power.keepAwake.activeMinutes".localized, remaining)
        }
    }

    private var keepAwakeEntries: [PurahDropdownEntry] {
        let mode = keepAwakeService.mode
        let isTimedMinutes: (Int) -> Bool = { target in
            if case .timed(let minutes, _) = mode { return minutes == target }
            return false
        }
        return [
            .item(PurahDropdownItem(
                id: "keepawake-off",
                title: "vitals.power.keepAwake.off".localized,
                systemImage: "moon.zzz",
                isSelected: mode == .off,
                action: {
                    keepAwakeService.apply(.off)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .separator("keepawake-presets"),
            .item(PurahDropdownItem(
                id: "keepawake-15m",
                title: "vitals.power.keepAwake.15m".localized,
                systemImage: "timer",
                isSelected: isTimedMinutes(15),
                action: {
                    keepAwakeService.apply(.minutes(15))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-1h",
                title: "vitals.power.keepAwake.1h".localized,
                systemImage: "timer",
                isSelected: isTimedMinutes(60),
                action: {
                    keepAwakeService.apply(.minutes(60))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-3h",
                title: "vitals.power.keepAwake.3h".localized,
                systemImage: "timer",
                isSelected: isTimedMinutes(180),
                action: {
                    keepAwakeService.apply(.minutes(180))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-indefinite",
                title: "vitals.power.keepAwake.indefinite".localized,
                systemImage: "infinity",
                isSelected: mode == .indefinite,
                action: {
                    keepAwakeService.apply(.indefinite)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            ))
        ]
    }

    private func chargeControlTriggerLabel(
        for effectiveMode: SMCChargeControlMode,
        supportsHardwareChargeControl: Bool
    ) -> String {
        guard supportsHardwareChargeControl else {
            return chargeAlertTriggerLabel(supportsHardwareChargeControl: false)
        }
        switch effectiveMode {
        case .chargeLimit(let percent):
            return String(format: "vitals.power.chargeLimit.active".localized, percent)
        case .forceDischarge(let target):
            return String(format: "vitals.power.discharge.active".localized, target)
        case .systemDefault:
            return chargeAlertTriggerLabel(supportsHardwareChargeControl: true)
        }
    }

    private func chargeAlertTriggerLabel(supportsHardwareChargeControl: Bool) -> String {
        let cfg = state.batteryAlertConfig
        switch (cfg.isLowerEnabled, cfg.isUpperEnabled) {
        case (true, true):
            return String(format: "vitals.power.chargeAlert.summaryBoth".localized, cfg.lowerPercent, cfg.upperPercent)
        case (false, true):
            return String(format: "vitals.power.chargeAlert.summaryUpper".localized, cfg.upperPercent)
        case (true, false):
            return String(format: "vitals.power.chargeAlert.summaryLower".localized, cfg.lowerPercent)
        case (false, false):
            return supportsHardwareChargeControl
                ? "vitals.power.chargeControl".localized
                : "vitals.power.chargeAlert.pill".localized
        }
    }

    private func chargeControlEntries(
        for effectiveMode: SMCChargeControlMode,
        supportsHardwareChargeControl: Bool
    ) -> [PurahDropdownEntry] {
        guard supportsHardwareChargeControl else {
            return chargeAlertEntries
        }
        var hardwareEntries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "hw-charge-default",
                title: "vitals.power.chargeLimit.default".localized,
                systemImage: "battery.100",
                isSelected: effectiveMode == .systemDefault,
                action: { selectHardwareChargeMode(.systemDefault) }
            )),
            .item(PurahDropdownItem(
                id: "hw-charge-70",
                title: String(format: "vitals.power.chargeLimit.preset".localized, 70),
                systemImage: "bolt.shield",
                isSelected: effectiveMode == .chargeLimit(percent: 70),
                action: { selectHardwareChargeMode(.chargeLimit(percent: 70)) }
            )),
            .item(PurahDropdownItem(
                id: "hw-charge-80",
                title: String(format: "vitals.power.chargeLimit.preset".localized, 80),
                systemImage: "bolt.shield",
                isSelected: effectiveMode == .chargeLimit(percent: 80),
                action: { selectHardwareChargeMode(.chargeLimit(percent: 80)) }
            )),
            .item(PurahDropdownItem(
                id: "hw-charge-90",
                title: String(format: "vitals.power.chargeLimit.preset".localized, 90),
                systemImage: "bolt.shield",
                isSelected: effectiveMode == .chargeLimit(percent: 90),
                action: { selectHardwareChargeMode(.chargeLimit(percent: 90)) }
            ))
        ]
        if case .chargeLimit(let percent) = effectiveMode,
           ![70, 80, 90].contains(percent) {
            hardwareEntries.append(
                .item(PurahDropdownItem(
                    id: "hw-charge-custom-\(percent)",
                    title: String(format: "vitals.power.chargeLimit.preset".localized, percent),
                    systemImage: "bolt.shield.fill",
                    isSelected: true,
                    action: { selectHardwareChargeMode(.chargeLimit(percent: percent)) }
                ))
            )
        }
        hardwareEntries.append(contentsOf: [
            .item(PurahDropdownItem(
                id: "hw-discharge-80",
                title: String(format: "vitals.power.discharge.preset".localized, 80),
                systemImage: "bolt.slash",
                isSelected: effectiveMode == .forceDischarge(targetPercent: 80),
                action: { selectHardwareChargeMode(.forceDischarge(targetPercent: 80)) }
            )),
            .separator("charge-reminders-section")
        ])
        return hardwareEntries + chargeAlertEntries
    }

    private func selectHardwareChargeMode(_ mode: SMCChargeControlMode) {
        Task { @MainActor in
            let permissions = PermissionManager.shared
            if permissions.status(for: .hardwareControl) != .authorized {
                let granted = await permissions.requestAccess(for: .hardwareControl)
                if !granted {
                    store.onToast?("vitals.power.hardwareControl.approvalHint".localized, "lock.shield")
                    return
                }
            }
            let reply = await hardwareControlService.setChargeMode(mode)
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

    private var chargeAlertEntries: [PurahDropdownEntry] {
        let cfg = state.batteryAlertConfig
        let upperStatus = cfg.isUpperEnabled ? "\(cfg.upperPercent)%" : "vitals.power.chargeAlert.off".localized
        let lowerStatus = cfg.isLowerEnabled ? "\(cfg.lowerPercent)%" : "vitals.power.chargeAlert.off".localized

        var upperChildren: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "upper-off",
                title: "vitals.power.chargeAlert.off".localized,
                isSelected: !cfg.isUpperEnabled,
                action: {
                    var updated = state.batteryAlertConfig
                    updated.isUpperEnabled = false
                    state.setBatteryAlertConfig(updated)
                }
            ))
        ]
        for percent in BatteryChargeAlertConfig.upperPresets {
            upperChildren.append(.item(PurahDropdownItem(
                id: "upper-\(percent)",
                title: "\(percent)%",
                isSelected: cfg.isUpperEnabled && cfg.upperPercent == percent,
                action: {
                    var updated = state.batteryAlertConfig
                    updated.isUpperEnabled = true
                    updated.upperPercent = percent
                    state.setBatteryAlertConfig(updated)
                }
            )))
        }

        var lowerChildren: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "lower-off",
                title: "vitals.power.chargeAlert.off".localized,
                isSelected: !cfg.isLowerEnabled,
                action: {
                    var updated = state.batteryAlertConfig
                    updated.isLowerEnabled = false
                    state.setBatteryAlertConfig(updated)
                }
            ))
        ]
        for percent in BatteryChargeAlertConfig.lowerPresets {
            lowerChildren.append(.item(PurahDropdownItem(
                id: "lower-\(percent)",
                title: "\(percent)%",
                isSelected: cfg.isLowerEnabled && cfg.lowerPercent == percent,
                action: {
                    var updated = state.batteryAlertConfig
                    updated.isLowerEnabled = true
                    updated.lowerPercent = percent
                    state.setBatteryAlertConfig(updated)
                }
            )))
        }

        return [
            .item(PurahDropdownItem(
                id: "charge-alert-upper",
                title: "\("vitals.power.chargeAlert.upper".localized): \(upperStatus)",
                systemImage: "battery.75",
                isSelected: cfg.isUpperEnabled,
                showsCheckmark: false,
                children: upperChildren
            )),
            .item(PurahDropdownItem(
                id: "charge-alert-lower",
                title: "\("vitals.power.chargeAlert.lower".localized): \(lowerStatus)",
                systemImage: "battery.25",
                isSelected: cfg.isLowerEnabled,
                showsCheckmark: false,
                children: lowerChildren
            ))
        ]
    }

    func batteryBand(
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

        return VStack(alignment: .leading, spacing: 4) {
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
            HStack(spacing: 4) {
                Text(footerText)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                keepAwakeDropdownPill(alignTrailing: true)
                chargeControlDropdownPill(metrics: metrics, powerColor: powerColor)
            }
            .font(.system(size: 7.5, design: .monospaced))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func showsPowerFlow(_ metrics: HardwareVitalsInfo) -> Bool {
        metrics.powerSystemWatts > 0
            || metrics.powerAdapterWatts > 0
            || metrics.batteryChargeWatts != 0
    }

    func powerFlowBand(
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
            if Self.hasPowerFlowFooter(metrics) {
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
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func powerFlowColumn(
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

    func onBatteryFlowFooter(_ metrics: HardwareVitalsInfo) -> String {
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

    func capacityWh(
        _ metrics: HardwareVitalsInfo
    ) -> (max: Double, design: Double)? {
        guard metrics.batteryVoltageVolts > 0 else { return nil }
        let maxWh = metrics.batteryMaxCapacityMAh / 1000.0 * metrics.batteryVoltageVolts
        let designWh = metrics.batteryDesignCapacityMAh / 1000.0 * metrics.batteryVoltageVolts
        guard maxWh > 0, designWh > 0 else { return nil }
        return (maxWh, designWh)
    }

    func capacityBand(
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

    func powerDetailCells(_ metrics: HardwareVitalsInfo) -> [(String, String)] {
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

    func formatWatts(_ value: Double) -> String {
        String(format: "%.1f W", value)
    }

    /// A negotiated adapter rating is a round number, so 100 W earns no
    /// trailing zero; a rating that really carries a decimal keeps it.
    func formatAdapterWatts(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded()
            ? String(format: "%.0f W", tenths)
            : String(format: "%.1f W", tenths)
    }

    func formatSignedWatts(_ value: Double) -> String {
        return String(format: "%+.1f W", value)
    }

    func formatWh(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    func noBatterySheet(
        metrics: HardwareVitalsInfo,
        powerColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: Self.vitalsTileGap) {
            vitalsTile(tint: powerColor, clipsContent: false) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        vitalsBandHeader(
                            title: "BATTERY",
                            detail: "vitals.power.noBattery".localized,
                            tint: powerColor
                        )
                        keepAwakeDropdownPill(alignTrailing: true)
                    }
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
            }
            .zIndex(10)

            if showsPowerFlow(metrics) {
                vitalsTile(tint: powerColor) {
                    powerFlowBand(
                        metrics: metrics,
                        powerColor: powerColor
                    )
                    .frame(height: Self.powerFlowNaturalHeight(for: metrics))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @MainActor
    enum BatteryState {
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

    func batteryState(_ metrics: HardwareVitalsInfo) -> BatteryState {
        if metrics.batteryLevel >= 100,
           !metrics.isCharging,
           metrics.powerSource == "AC Power" {
            return .fullyCharged
        }
        return metrics.isCharging ? .charging : .onBattery
    }

    func batteryFooter(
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
}
