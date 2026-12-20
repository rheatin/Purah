// Sources/PurahUI/Settings/PurahEdgeGateMeterView.swift
import SwiftUI
import PurahCore

public struct PurahEdgeGateMeterView: View {
    public let store: PurahWorkspaceStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var theme: ThemeManager {
        ThemeManager.shared
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(store: PurahWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        let palette = theme.palette
        let thresholdBadge: String = {
            if store.edgeTriggerMode == .hoverDwell {
                return SettingsUXCopy.format(
                    "interaction.trigger.liveMeter.dwellBadge",
                    "%d ms Dwell",
                    Int(store.activeInitialDwellSeconds * 1000)
                )
            } else {
                return SettingsUXCopy.format(
                    "interaction.trigger.liveMeter.barrierBadge",
                    "%d px Barrier",
                    Int(store.activePushResistanceBarrier)
                )
            }
        }()

        let statusText: String = {
            switch store.onboardingGateState {
            case .idle:
                return "interaction.trigger.liveMeter.idle".localized
            case .dwelling:
                return String(
                    format: "interaction.trigger.liveMeter.dwelling".localized,
                    store.onboardingGateCurrentValue,
                    store.onboardingGateTargetValue
                )
            case .pushing:
                return String(
                    format: "interaction.trigger.liveMeter.pushing".localized,
                    store.onboardingGateCurrentValue,
                    store.onboardingGateTargetValue
                )
            case .suppressedFling:
                return String(
                    format: "interaction.trigger.liveMeter.suppressedFling".localized,
                    store.onboardingGateCurrentValue
                )
            case .opened:
                return "interaction.trigger.liveMeter.opened".localized
            }
        }()

        let statusColor: Color = {
            switch store.onboardingGateState {
            case .suppressedFling:
                return tokens.warningAccent
            case .opened:
                return tokens.successAccent
            case .idle, .dwelling, .pushing:
                return palette.primaryAccent
            }
        }()

        VStack(alignment: .leading, spacing: 8) {
            // Header Row
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg.rectangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(palette.primaryAccent)
                Text("interaction.trigger.liveMeter.title".localized)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.hudPrimaryInk)

                Spacer()

                Text(thresholdBadge)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(palette.primaryAccent.opacity(0.14))
                    .clipShape(Capsule())

                Text("\(Int(store.onboardingGateProgress * 100))%")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(statusColor)
                    .frame(width: 38, alignment: .trailing)
            }

            // Progress Bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(tokens.hudPrimaryInk.opacity(0.08))
                        .frame(height: 6)
                    Capsule()
                        .fill(statusColor)
                        .frame(width: max(geo.size.width * CGFloat(store.onboardingGateProgress), 4), height: 6)
                        .animation(reduceMotion ? nil : PurahMotionPolicy.hover, value: store.onboardingGateProgress)
                }
            }
            .frame(height: 6)

            // Live Status Text
            Text(statusText)
                .font(.system(size: 9.5, weight: .medium, design: .rounded))
                .foregroundColor(store.onboardingGateState == .idle ? tokens.hudSecondaryInk : statusColor)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(tokens.hudPrimaryInk.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(
                    store.onboardingGateState == .suppressedFling ? tokens.warningAccent.opacity(0.6) :
                    (store.onboardingGateState == .opened ? tokens.successAccent.opacity(0.6) : tokens.cardBorder.opacity(0.2)),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("interaction.trigger.liveMeter.title".localized)
        .accessibilityValue("\(thresholdBadge), \(Int(store.onboardingGateProgress * 100))%, \(statusText)")
    }
}
