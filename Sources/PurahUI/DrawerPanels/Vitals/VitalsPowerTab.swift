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
        // The battery instruments are fixed: bars, the ribbon, the flow
        // columns, the control row and CAPACITY keep their natural height at
        // every drawer size. The extra height belongs to the energy process list.
        let naturalContent = Self.scopeControlHeight
            + Self.powerControlRowHeight
            + Self.batteryBandNaturalHeight
            + Self.powerDetailNaturalHeight
            + Self.vitalsTileGap * 3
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

            vitalsTile(tint: nil, clipsContent: false) {
                vitalsPowerControlRow(hasBattery: true, powerColor: powerColor)
                    .frame(height: Self.powerControlRowHeight)
            }
            .zIndex(10)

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

    static let powerControlRowHeight: CGFloat = 28
    static let batteryBandNaturalHeight: CGFloat = 96
    static let powerFlowNaturalHeight: CGFloat = 103
    static let capacityBandNaturalHeight: CGFloat = 62
    static let powerDetailNaturalHeight: CGFloat = 30

    func vitalsPowerControlRow(
        hasBattery: Bool,
        powerColor: Color
    ) -> some View {
        let awakeActive = keepAwakeService.isActive
        let awakeTint = tokens.warningAccent.adaptiveInk(for: colorScheme)
        let alertConfig = state.batteryAlertConfig
        let alertActive = alertConfig.isUpperEnabled || alertConfig.isLowerEnabled

        return HStack(spacing: 6) {
            PurahDropdown(
                entries: keepAwakeEntries,
                presentation: .inline(expandsUpward: false, alignTrailing: false),
                panelWidth: 168,
                panelMaxHeight: 180,
                triggerHeight: 20
            ) {
                HStack(spacing: 4) {
                    Image(systemName: awakeActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(awakeActive ? awakeTint : tokens.hudSecondaryInk)
                    Text(keepAwakeTriggerLabel)
                        .font(.system(size: 8.5, weight: awakeActive ? .bold : .medium, design: .monospaced))
                        .foregroundColor(awakeActive ? awakeTint : tokens.hudPrimaryInk.opacity(0.85))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .bold))
                        .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
                }
                .padding(.horizontal, 6)
                .frame(height: 20)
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

            Spacer(minLength: 4)

            if hasBattery {
                PurahDropdown(
                    entries: chargeAlertEntries,
                    presentation: .inline(expandsUpward: false, alignTrailing: true),
                    panelWidth: 188,
                    panelMaxHeight: 200,
                    triggerHeight: 20
                ) {
                    HStack(spacing: 4) {
                        Image(systemName: alertActive ? "bell.badge.fill" : "bell")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(alertActive ? powerColor : tokens.hudSecondaryInk)
                        Text(chargeAlertTriggerLabel)
                            .font(.system(size: 8.5, weight: alertActive ? .bold : .medium, design: .monospaced))
                            .foregroundColor(alertActive ? powerColor : tokens.hudPrimaryInk.opacity(0.85))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 6, weight: .bold))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.8))
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(
                        RoundedRectangle(
                            cornerRadius: CGFloat(tokens.geometry.controlRadius),
                            style: .continuous
                        )
                        .fill(
                            alertActive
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
                            alertActive ? powerColor.opacity(0.45) : tokens.cardBorder.opacity(0.45),
                            lineWidth: 0.5
                        )
                    )
                }
                .help("vitals.power.chargeAlert.help".localized)
                .accessibilityLabel("vitals.power.chargeAlert.help".localized)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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
                    keepAwakeService.turnOff()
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
                    keepAwakeService.setPreset(minutes: 15)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-1h",
                title: "vitals.power.keepAwake.1h".localized,
                systemImage: "timer",
                isSelected: isTimedMinutes(60),
                action: {
                    keepAwakeService.setPreset(minutes: 60)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-3h",
                title: "vitals.power.keepAwake.3h".localized,
                systemImage: "timer",
                isSelected: isTimedMinutes(180),
                action: {
                    keepAwakeService.setPreset(minutes: 180)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            )),
            .item(PurahDropdownItem(
                id: "keepawake-indefinite",
                title: "vitals.power.keepAwake.indefinite".localized,
                systemImage: "infinity",
                isSelected: mode == .indefinite,
                action: {
                    keepAwakeService.setPreset(minutes: nil)
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
            ))
        ]
    }

    private var chargeAlertTriggerLabel: String {
        let cfg = state.batteryAlertConfig
        switch (cfg.isLowerEnabled, cfg.isUpperEnabled) {
        case (true, true):
            return String(format: "vitals.power.chargeAlert.summaryBoth".localized, cfg.lowerPercent, cfg.upperPercent)
        case (false, true):
            return String(format: "vitals.power.chargeAlert.summaryUpper".localized, cfg.upperPercent)
        case (true, false):
            return String(format: "vitals.power.chargeAlert.summaryLower".localized, cfg.lowerPercent)
        case (false, false):
            return "vitals.power.chargeAlert".localized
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
            vitalsTile(tint: nil, clipsContent: false) {
                vitalsPowerControlRow(hasBattery: false, powerColor: powerColor)
                    .frame(height: Self.powerControlRowHeight)
            }
            .zIndex(10)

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
