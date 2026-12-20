// Sources/PurahUI/Common/PurahRecessedWell.swift
import SwiftUI
import PurahCore

/// Physical sunken/recessed well surface driven strictly by `tokens.surfaceSpec`
/// (`recessedFillStyle`, `wellInnerShadows`, `wellOuterShadows`, `wellStrokes`,
/// and pluggable `PurahSurfaceCustomChromeLayer`) paired with a focus ring.
public struct PurahRecessedWellModifier: ViewModifier {
    public var cornerRadius: CGFloat?
    public var isFocused: Bool
    public var accentColor: Color?
    public var themePack: PurahThemePack?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        cornerRadius: CGFloat? = nil,
        isFocused: Bool = false,
        accentColor: Color? = nil,
        themePack: PurahThemePack? = nil
    ) {
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
        self.accentColor = accentColor
        self.themePack = themePack
    }

    public func body(content: Content) -> some View {
        let tokens = themePack.map { PurahSurfaceTokens(themePack: $0, colorScheme: colorScheme) }
            ?? PurahSurfaceTokens(colorScheme: colorScheme)
        let spec = tokens.surfaceSpec
        let radius = cornerRadius ?? CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let focusColor = (accentColor ?? tokens.primaryAccent).adaptiveInk(for: tokens.colorScheme)
        let isDark = tokens.isDark
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .recessedWell)

        content
            .background(
                ZStack {
                    if reduceTransparency {
                        shape.fill(tokens.surface2)
                    } else {
                        shape.fill(tokens.recessedWellFill)
                        if !isDark && spec.recessedFillStyle == .darkenedCutout {
                            shape.fill(tokens.hudPrimaryInk.opacity(0.035))
                        }
                        if !replacesAll {
                            PurahInnerShadowStackOverlay(
                                shape: shape,
                                shadows: spec.wellInnerShadows,
                                tokens: tokens,
                                accent: focusColor
                            )
                        }
                    }
                    PurahSurfaceCustomChromeLayer(
                        tokens: tokens,
                        slot: .recessedWell,
                        placement: .underlay,
                        cornerRadius: radius,
                        isFocused: isFocused,
                        accentColor: focusColor,
                        surfaceFillHex: tokens.variant.surface3Hex
                    )
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            )
            // Never `.clipShape(shape)` `content` itself: inline `PurahDropdown`
            // panels mounted inside a recessed well (such as TodoDrawerView's
            // quick-add bar) extend below the well and would be clipped out of
            // view and hit-testing.
            .overlay(
                ZStack {
                    if isFocused && !reduceTransparency {
                        shape
                            .inset(by: -1.25)
                            .strokeBorder(
                                focusColor.opacity(isDark ? 0.22 : 0.16),
                                lineWidth: 2.0
                            )
                    }

                    if reduceTransparency {
                        shape.strokeBorder(
                            isFocused ? focusColor : tokens.hairlineBorder,
                            lineWidth: isFocused ? max(1.2, CGFloat(tokens.geometry.borderWidth) + 0.4) : CGFloat(tokens.geometry.borderWidth)
                        )
                    } else {
                        PurahStrokeStackOverlay(
                            shape: shape,
                            strokes: spec.wellStrokes,
                            slot: .recessedWell,
                            tokens: tokens,
                            accent: focusColor,
                            borderColorOverride: isFocused
                                ? focusColor.opacity(isDark ? 0.78 : 0.68)
                                : nil,
                            borderWidthBoost: isFocused ? 0.35 : 0.0
                        )

                        if isFocused
                            && !spec.wellStrokes.contains(where: { $0.colorRole == .border })
                            && !PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: .recessedWell) {
                            shape.strokeBorder(
                                focusColor.opacity(isDark ? 0.78 : 0.68),
                                lineWidth: max(1.1, CGFloat(tokens.geometry.borderWidth) + 0.35)
                            )
                        }
                    }

                    PurahSurfaceCustomChromeLayer(
                        tokens: tokens,
                        slot: .recessedWell,
                        placement: .overlay,
                        cornerRadius: radius,
                        isFocused: isFocused,
                        accentColor: focusColor,
                        surfaceFillHex: tokens.variant.surface3Hex
                    )
                    .clipShape(shape)
                }
                .allowsHitTesting(false)
            )
            .background {
                if !reduceTransparency && !spec.wellOuterShadows.isEmpty {
                    PurahSeatedShadowStackBackground(
                        shape: shape,
                        baseFill: tokens.recessedWellFill,
                        shadows: spec.wellOuterShadows,
                        tokens: tokens,
                        accent: focusColor
                    )
                }
            }
            .animation(
                PurahMotionPolicy.animation(PurahMotionPolicy.micro, reduceMotion: reduceMotion),
                value: isFocused
            )
    }
}

public extension View {
    func purahRecessedWell(
        cornerRadius: CGFloat? = nil,
        isFocused: Bool = false,
        accentColor: Color? = nil,
        themePack: PurahThemePack? = nil
    ) -> some View {
        modifier(
            PurahRecessedWellModifier(
                cornerRadius: cornerRadius,
                isFocused: isFocused,
                accentColor: accentColor,
                themePack: themePack
            )
        )
    }
}
