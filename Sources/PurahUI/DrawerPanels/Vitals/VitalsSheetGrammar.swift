// Sources/PurahUI/DrawerPanels/Vitals/VitalsSheetGrammar.swift
import SwiftUI
import AppKit
import PurahCore

/// The sheet grammar every Vitals tab shares: scope rows, tiles, detail cells
/// and their gaps.
///
/// Split out of `HardwareVitalsDrawerView` so a tab is defined by its own
/// instrumentation, not by a copy of the chrome.

extension HardwareVitalsDrawerView {
    // MARK: - Shared Sheet Grammar

    func vitalsBandHeader(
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
                    .monospacedDigit()
                    .foregroundColor(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    /// One time window per dashboard, drawn above the instruments so the
    /// choice is explicit. A click on any band still cycles the same page
    /// value, but the chart is no longer the only place the choice lives.
    func vitalsScopeRow(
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

    func vitalsLegend(_ items: [(String, String, Color)]) -> some View {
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
                        .monospacedDigit()
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.8))
                        .lineLimit(1)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
        }
    }

    func vitalsCompositionBar(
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

    var vitalsHairline: some View {
        Rectangle()
            .fill(tokens.hudPrimaryInk.opacity(0.10))
            .frame(height: 0.6)
    }

    func vitalsDetailCells(_ cells: [(String, String)]) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                VStack(alignment: .leading, spacing: 1) {
                    Text(cell.0)
                        .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                    Text(cell.1)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .monospacedDigit()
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
    func throughputDomain(_ series: [[VitalsBucket]]) -> VitalsColumnDomain {
        let maximumBytes = series.flatMap { $0 }.map(\.mean).max() ?? 0
        let ceilingBytes = VitalsThroughputDomain.ceiling(for: max(maximumBytes, 0))
        return .log(lower: 1_024, upper: ceilingBytes)
    }
}
