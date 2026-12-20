// Sources/PurahUI/Common/PurahItemCard.swift
import SwiftUI
import PurahCore

/// One framed row, shared by the Shelf, the Script Runway and the per-script
/// drawer card.
///
/// The frame is always present — a row that only exists under the pointer is a
/// row you cannot aim at — and `isHovered` changes only its fill, border and glow.
/// All elevation, inner relief, stroke passes, and custom surface chrome flow
/// strictly from `tokens.surfaceSpec` with zero style-specific branching.
public struct PurahItemCardModifier: ViewModifier {
    public var accent: Color
    public var isHovered: Bool
    /// Running, or otherwise occupied (a run in flight, a drop target).
    public var isActive: Bool
    public var isSelected: Bool
    public var cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func effectiveAccent(for tokens: PurahSurfaceTokens) -> Color {
        accent.adaptiveInk(for: tokens.colorScheme)
    }

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let spec = tokens.surfaceSpec
        let radius = cornerRadius == PurahItemRhythm.rowCornerRadius
            ? CGFloat(tokens.geometry.cardRadius)
            : cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isHighlighted = isHovered || isActive
        let hasInteractiveBorder = isSelected || isHighlighted
        let hasBorderPass = spec.cardStrokes.contains { $0.colorRole == .border }
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .elevatedCard)

        let hasCustomRenderer = tokens.surfaceSpec.renderer != nil

        let glowRadius: CGFloat = tokens.glowEnabled
            ? max(3.0, 3.0 * CGFloat(tokens.glowStrength / 0.30))
            : 0.0
        let glowScale = min(1.25, max(0.5, tokens.glowStrength / 0.35))

        content
            .background(
                Group {
                    if tokens.isDark && tokens.glowEnabled && !reduceTransparency && isHighlighted {
                        shape
                            .stroke(accent.opacity((isActive ? 0.45 : 0.34) * glowScale), lineWidth: 3)
                            .blur(radius: glowRadius)
                            .opacity(isHighlighted ? 1 : 0)
                    }
                }
            )
            .background(
                ZStack {
                    PurahSeatedShadowStackBackground(
                        shape: shape,
                        baseFill: baseFill(tokens: tokens),
                        shadows: reduceTransparency ? [] : spec.cardOuterShadows,
                        tokens: tokens,
                        accent: accent,
                        opacityMultiplier: isHighlighted ? 1.25 : 0.85,
                        radiusScale: isHighlighted ? 1.30 : 0.90
                    )
                    shape.fill(stateTintFill(tokens: tokens))
                    if !replacesAll && spec.topLightSheenStrength > 0.001 {
                        PurahTopLightSheenOverlay(
                            strength: spec.topLightSheenStrength * 0.55,
                            isDark: tokens.isDark,
                            backdropMode: spec.backdropMode,
                            crispness: spec.sheenSpecularCrispness
                        )
                        .clipShape(shape)
                    }
                    if hasCustomRenderer {
                        PurahSurfaceCustomChromeLayer(
                            tokens: tokens,
                            slot: .elevatedCard,
                            placement: .underlay,
                            cornerRadius: radius,
                            isHovered: isHighlighted,
                            isFocused: isSelected,
                            accentColor: accent,
                            surfaceFillHex: tokens.variant.cardFillHex
                        )
                        .clipShape(shape)
                    }
                }
            )
            .overlay(
                ZStack {
                    if !replacesAll && !spec.cardInnerShadows.isEmpty {
                        PurahInnerShadowStackOverlay(
                            shape: shape,
                            shadows: spec.cardInnerShadows,
                            tokens: tokens,
                            accent: accent
                        )
                    }

                    if !spec.cardStrokes.isEmpty {
                        PurahStrokeStackOverlay(
                            shape: shape,
                            strokes: spec.cardStrokes,
                            slot: .elevatedCard,
                            tokens: tokens,
                            accent: accent,
                            borderColorOverride: hasInteractiveBorder ? border(tokens: tokens) : nil,
                            borderWidthBoost: isSelected ? 0.6 : 0.0
                        )
                    }

                    if hasInteractiveBorder && !hasBorderPass
                        && !PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: .elevatedCard) {
                        shape.strokeBorder(
                            border(tokens: tokens),
                            lineWidth: isSelected ? 1.2 : 0.85
                        )
                    }

                    if hasCustomRenderer {
                        PurahSurfaceCustomChromeLayer(
                            tokens: tokens,
                            slot: .elevatedCard,
                            placement: .overlay,
                            cornerRadius: radius,
                            isHovered: isHighlighted,
                            isFocused: isSelected,
                            accentColor: accent,
                            surfaceFillHex: tokens.variant.cardFillHex
                        )
                        .clipShape(shape)
                    }
                }
                .allowsHitTesting(false)
            )
            .animation(
                PurahMotionPolicy.animation(PurahMotionPolicy.hover, reduceMotion: reduceMotion),
                value: (isHovered ? 1 : 0) | (isActive ? 2 : 0) | (isSelected ? 4 : 0)
            )
    }

    private func baseFill(tokens: PurahSurfaceTokens) -> Color {
        if tokens.isDark {
            if tokens.surfaceSpec.backdropMode == .hudGlass {
                return tokens.hudPrimaryInk.opacity(0.035)
            }
            return tokens.surfaceSpec.cardInnerShadows.isEmpty ? tokens.controlFill : tokens.cardFill
        } else {
            return isHovered ? tokens.controlElevatedFill : tokens.cardFill
        }
    }

    private func stateTintFill(tokens: PurahSurfaceTokens) -> Color {
        let inkAccent = effectiveAccent(for: tokens)
        if tokens.isDark {
            if isSelected { return accent.opacity(0.20) }
            if isActive { return accent.opacity(0.14) }
            if isHovered { return accent.opacity(0.09) }
            return .clear
        } else {
            if isSelected { return inkAccent.opacity(0.13) }
            if isActive { return inkAccent.opacity(0.09) }
            if isHovered { return inkAccent.opacity(0.045) }
            return .clear
        }
    }

    private func border(tokens: PurahSurfaceTokens) -> Color {
        let inkAccent = effectiveAccent(for: tokens)
        if tokens.isDark {
            if isSelected { return accent }
            if isActive { return accent.opacity(0.40) }
            if isHovered { return accent.opacity(0.55) }
            return tokens.cardBorder
        } else {
            if isSelected { return inkAccent.opacity(0.75) }
            if isActive { return inkAccent.opacity(0.42) }
            if isHovered { return inkAccent.opacity(0.48) }
            return tokens.cardBorder
        }
    }
}

public extension View {
    func purahItemCard(
        accent: Color,
        isHovered: Bool,
        isActive: Bool = false,
        isSelected: Bool = false,
        cornerRadius: CGFloat = PurahItemRhythm.rowCornerRadius
    ) -> some View {
        modifier(PurahItemCardModifier(
            accent: accent,
            isHovered: isHovered,
            isActive: isActive,
            isSelected: isSelected,
            cornerRadius: cornerRadius
        ))
    }
}
