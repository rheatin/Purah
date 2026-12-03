// Sources/PurahUI/Settings/PurahThemeMiniStageView.swift
import SwiftUI
import PurahCore

/// Miniature (~58pt) live tactile preview stage for a `PurahThemePack`.
///
/// Renders the pack's real surface specification (`tokens.surfaceSpec`), material
/// grain/bundled texture, top ambient light sheen, parametric shadows & strokes,
/// custom surface chrome (`PurahSurfaceCustomChromeLayer`), a `-Z` sunken search
/// well on the left, and a `+Z` raised tactile keycap pill on the right.
public struct PurahThemeMiniStageView: View {
    public let pack: PurahThemePack

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(pack: PurahThemePack) {
        self.pack = pack
    }

    private var effectivePack: PurahThemePack {
        let manager = ThemeManager.shared
        let active = manager.activeThemePack
        if pack.id == active.id {
            return active
        }
        if manager.rawThemePack(for: pack.id) != nil {
            return manager.resolvedThemePack(for: pack.id)
        }
        return pack
    }

    public var body: some View {
        let resolvedPack = effectivePack
        let tokens = PurahSurfaceTokens(themePack: resolvedPack, colorScheme: colorScheme)
        let spec = tokens.surfaceSpec
        let isDark = tokens.isDark
        let stageRadius = CGFloat(min(max(tokens.geometry.drawerOuterRadius, 5), 12))
        let stageShape = RoundedRectangle(cornerRadius: stageRadius, style: .continuous)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        HStack(spacing: 8) {
            // Left: -Z sunken search well
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(accentInk)

                VStack(alignment: .leading, spacing: 2.5) {
                    Capsule()
                        .fill(tokens.hudPrimaryInk.opacity(isDark ? 0.52 : 0.45))
                        .frame(width: 34, height: 2.5)
                    Capsule()
                        .fill(tokens.hudSecondaryInk.opacity(isDark ? 0.42 : 0.36))
                        .frame(width: 22, height: 2.0)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .purahRecessedWell(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                isFocused: false,
                accentColor: tokens.primaryAccent,
                themePack: resolvedPack
            )

            // Right: +Z raised tactile keycap pill
            miniKeycapPill(tokens: tokens)
        }
        .padding(8)
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(stageBackdrop(tokens: tokens, stageRadius: stageRadius))
        .clipShape(stageShape)
        .overlay(stageRimOverlay(tokens: tokens, shape: stageShape, stageRadius: stageRadius))
        .background {
            if !reduceTransparency && !spec.cardOuterShadows.isEmpty {
                PurahSeatedShadowStackBackground(
                    shape: stageShape,
                    baseFill: Color(hex: tokens.variant.drawerFillHex),
                    shadows: spec.cardOuterShadows,
                    tokens: tokens,
                    accent: tokens.primaryAccent,
                    opacityMultiplier: 0.72,
                    radiusScale: 0.85
                )
            }
        }
    }

    @ViewBuilder
    private func miniKeycapPill(tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let spec = tokens.surfaceSpec
        let radius = CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .tactileButton)

        HStack(spacing: 5) {
            Circle()
                .fill(tokens.primaryAccent)
                .frame(width: 6, height: 6)
                .shadow(
                    color: tokens.glowEnabled ? tokens.primaryAccent.opacity(0.55) : .clear,
                    radius: tokens.glowEnabled ? 2.5 : 0
                )

            Capsule()
                .fill(tokens.hudPrimaryInk.opacity(isDark ? 0.72 : 0.65))
                .frame(width: 20, height: 3)

            Capsule()
                .fill(accentInk.opacity(0.80))
                .frame(width: 3, height: 10)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxHeight: .infinity)
        .background(
            ZStack {
                PurahSeatedShadowStackBackground(
                    shape: shape,
                    baseFill: tokens.controlElevatedFill,
                    shadows: reduceTransparency ? [] : spec.buttonOuterShadows,
                    tokens: tokens,
                    accent: tokens.primaryAccent
                )
                if !replacesAll {
                    PurahTopLightSheenOverlay(
                        strength: spec.topLightSheenStrength * 0.68,
                        isDark: isDark,
                        backdropMode: spec.backdropMode,
                        crispness: spec.sheenSpecularCrispness
                    )
                    .clipShape(shape)
                }
                PurahSurfaceCustomChromeLayer(
                    tokens: tokens,
                    slot: .tactileButton,
                    placement: .underlay,
                    cornerRadius: radius,
                    accentColor: tokens.primaryAccent,
                    surfaceFillHex: tokens.variant.controlElevatedFillHex
                )
                .clipShape(shape)
            }
        )
        .overlay(
            ZStack {
                if !replacesAll {
                    PurahInnerShadowStackOverlay(
                        shape: shape,
                        shadows: spec.cardInnerShadows,
                        tokens: tokens,
                        accent: tokens.primaryAccent
                    )
                }

                PurahStrokeStackOverlay(
                    shape: shape,
                    strokes: spec.buttonStrokes,
                    slot: .tactileButton,
                    tokens: tokens,
                    accent: tokens.primaryAccent
                )

                PurahSurfaceCustomChromeLayer(
                    tokens: tokens,
                    slot: .tactileButton,
                    placement: .overlay,
                    cornerRadius: radius,
                    accentColor: tokens.primaryAccent,
                    surfaceFillHex: tokens.variant.controlElevatedFillHex
                )
                .clipShape(shape)
            }
            .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func stageBackdrop(tokens: PurahSurfaceTokens, stageRadius: CGFloat) -> some View {
        let isDark = tokens.isDark
        let variant = tokens.variant
        let spec = tokens.surfaceSpec
        let secondary = tokens.primaryAccent.harmonicSecondary()
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .drawerContainer)

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface0)
            } else {
                switch spec.backdropMode {
                case .hudGlass:
                    // Simulate frosted glass refraction cleanly inside opaque settings cards
                    LinearGradient(
                        colors: isDark
                            ? [Color(hex: "#192438"), Color(hex: "#121A2B")]
                            : [Color(hex: "#DCE9F8"), Color(hex: "#EDF2F8")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .allowsHitTesting(false)
                    let hudTintOpacity = isDark
                        ? min(max(0.24 + (variant.drawerFillOpacity - 0.40) * 0.80, 0.20), 0.72)
                        : min(max(0.32 + (variant.drawerFillOpacity - 0.40) * 0.85, 0.26), 0.82)
                    Rectangle()
                        .fill(Color(hex: variant.drawerFillHex).opacity(hudTintOpacity))
                        .allowsHitTesting(false)
                case .frostedMaterial:
                    Rectangle()
                        .fill(.regularMaterial)
                        .allowsHitTesting(false)
                    Rectangle()
                        .fill(Color(hex: variant.drawerFillHex).opacity(variant.drawerFillOpacity))
                        .allowsHitTesting(false)
                case .opaqueMatte:
                    Rectangle()
                        .fill(Color(hex: variant.drawerFillHex).opacity(max(variant.drawerFillOpacity, 0.82)))
                        .allowsHitTesting(false)
                }

                if variant.auroraEnabled && !replacesAll {
                    LinearGradient(
                        stops: [
                            .init(color: tokens.primaryAccent.opacity(isDark ? 0.16 : 0.08), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.09 : 0.04), location: 0.65),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(min(max(variant.auroraStrength / 0.42, 0.0), 1.6))
                    .allowsHitTesting(false)
                }

                if !replacesAll {
                    PurahTopLightSheenOverlay(
                        strength: spec.topLightSheenStrength,
                        isDark: isDark,
                        backdropMode: spec.backdropMode,
                        crispness: spec.sheenSpecularCrispness
                    )

                    PurahMaterialGrainOverlay(
                        texture: spec.texture,
                        themeId: tokens.themeId,
                        isDark: isDark,
                        store: ThemeManager.shared.packStore
                    )
                }
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .drawerContainer,
                placement: .underlay,
                cornerRadius: stageRadius,
                accentColor: tokens.primaryAccent,
                surfaceFillHex: variant.drawerFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
        }
    }

    @ViewBuilder
    private func stageRimOverlay(
        tokens: PurahSurfaceTokens,
        shape: RoundedRectangle,
        stageRadius: CGFloat
    ) -> some View {
        let spec = tokens.surfaceSpec
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .drawerContainer)

        ZStack {
            if reduceTransparency {
                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: CGFloat(tokens.geometry.borderWidth)
                )
            } else {
                if !replacesAll {
                    PurahInnerShadowStackOverlay(
                        shape: shape,
                        shadows: spec.cardInnerShadows,
                        tokens: tokens,
                        accent: tokens.primaryAccent
                    )
                }

                PurahStrokeStackOverlay(
                    shape: shape,
                    strokes: spec.drawerStrokes,
                    slot: .drawerContainer,
                    tokens: tokens,
                    accent: tokens.primaryAccent
                )
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .drawerContainer,
                placement: .overlay,
                cornerRadius: stageRadius,
                accentColor: tokens.primaryAccent,
                surfaceFillHex: tokens.variant.drawerFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
            .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}
