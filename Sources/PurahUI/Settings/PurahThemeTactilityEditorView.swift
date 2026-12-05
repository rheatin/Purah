// Sources/PurahUI/Settings/PurahThemeTactilityEditorView.swift
import SwiftUI
import PurahCore

/// Declarative, non-destructive tactile material fine-tune panel bound to
/// `ThemeManager.shared` per-theme overrides (`purah.themePackOverrides`).
public struct PurahThemeTactilityEditorView: View {
    public let themePackId: String
    public let showsCardChrome: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(themePackId: String, showsCardChrome: Bool = true) {
        self.themePackId = themePackId
        self.showsCardChrome = showsCardChrome
    }

    private var themeManager: ThemeManager { ThemeManager.shared }
    private var isDark: Bool { colorScheme == .dark }
    private var rawPack: PurahThemePack {
        themeManager.rawThemePack(for: themePackId) ?? themeManager.activeThemePack
    }
    private var resolvedPack: PurahThemePack {
        themeManager.resolvedThemePack(for: themePackId)
    }
    private var hasOverrides: Bool {
        themeManager.hasOverrides(for: themePackId)
    }
    private var descriptors: [PurahThemeSettingDescriptor] {
        if let custom = rawPack.customizableSettings, !custom.isEmpty {
            return custom
        }
        return PurahThemeSettingDescriptor.defaultDescriptors(for: rawPack)
    }

    public var body: some View {
        let tokens = PurahSurfaceTokens(themePack: resolvedPack, colorScheme: colorScheme)
        if showsCardChrome {
            PurahSettingsCard(title: "theme.tactility.title".localized, icon: "slider.horizontal.3") {
                editorBody(tokens: tokens)
            }
        } else {
            editorBody(tokens: tokens)
        }
    }

    @ViewBuilder
    private func editorBody(tokens: PurahSurfaceTokens) -> some View {
        let variant = resolvedPack.resolvedVariant(forDark: isDark)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(resolvedPack.name)
                        .font(tokens.displayFont(size: 12, weight: .semibold))
                        .foregroundColor(tokens.hudPrimaryInk)

                    Text("theme.tactility.subtitle".localized)
                        .font(.caption2)
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button {
                    withAnimation(PurahMotionPolicy.confirm) {
                        themeManager.resetOverrides(for: themePackId)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("theme.tactility.reset".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .foregroundColor(hasOverrides ? tokens.primaryAccent.adaptiveInk(for: colorScheme) : .secondary)
                }
                .buttonStyle(TactileKeycapButtonStyle(
                    cornerRadius: CGFloat(tokens.geometry.controlRadius),
                    fillColor: hasOverrides ? tokens.primaryAccent.opacity(0.14) : tokens.controlFill,
                    borderColor: hasOverrides ? tokens.primaryAccent.opacity(0.45) : tokens.cardBorder
                ))
                .disabled(!hasOverrides)
                .help("theme.tactility.reset".localized)
                .accessibilityLabel("theme.tactility.reset".localized)
            }

            Divider()
                .background(tokens.hairlineBorder.opacity(0.5))

            PurahThemeMiniStageView(pack: resolvedPack)

            VStack(alignment: .leading, spacing: 10) {
                ForEach(descriptors, id: \.key) { descriptor in
                    let currentValue = resolvedValue(for: descriptor.key, pack: resolvedPack, variant: variant)
                    PurahThemedSliderRow(
                        title: localizedLabel(for: descriptor),
                        value: Binding(
                            get: { resolvedValue(for: descriptor.key, pack: resolvedPack, variant: variant) },
                            set: { newValue in
                                let stepped: Double
                                if descriptor.key == .borderWidth {
                                    stepped = (newValue * 20.0).rounded() / 20.0
                                } else {
                                    stepped = (newValue * 100.0).rounded() / 100.0
                                }
                                let clamped = min(max(stepped, descriptor.minValue), descriptor.maxValue)
                                themeManager.setOverride(clamped, for: descriptor.key, themeId: themePackId)
                            }
                        ),
                        range: descriptor.minValue...descriptor.maxValue,
                        step: nil,
                        valueBadgeText: formattedBadge(for: descriptor.key, value: currentValue)
                    )
                }
            }
        }
    }

    private func localizedLabel(for descriptor: PurahThemeSettingDescriptor) -> String {
        let trimmed = descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let localized = trimmed.localized
            if localized != trimmed {
                return localized
            }
            if !trimmed.hasPrefix("theme.") {
                return trimmed
            }
        }
        switch descriptor.key {
        case .grainIntensity:
            return "theme.tactility.grainIntensity".localized
        case .topLightSheenStrength:
            return "theme.tactility.topLightSheen".localized
        case .elevatedSpecularStrength:
            return "theme.tactility.elevatedSpecular".localized
        case .recessedInnerShadowStrength:
            return "theme.tactility.recessedShadow".localized
        case .drawerFillOpacity:
            return "theme.tactility.drawerFillOpacity".localized
        case .auroraStrength:
            return "theme.tactility.auroraStrength".localized
        case .glowStrength:
            return "theme.tactility.glowStrength".localized
        case .borderWidth:
            return "theme.tactility.borderWidth".localized
        }
    }

    private func resolvedValue(
        for key: PurahThemeSettingKey,
        pack: PurahThemePack,
        variant: PurahThemeVariant
    ) -> Double {
        themeManager.overrideValue(for: key, themeId: themePackId, isDark: isDark)
    }

    private func formattedBadge(for key: PurahThemeSettingKey, value: Double) -> String {
        switch key {
        case .borderWidth:
            return String(format: "%.1f pt", value)
        default:
            return "\(Int((value * 100).rounded()))%"
        }
    }
}
