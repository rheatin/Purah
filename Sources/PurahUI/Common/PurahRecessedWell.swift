// Sources/PurahUI/Common/PurahRecessedWell.swift
import SwiftUI
import PurahCore

/// Physical sunken/recessed well surface (top inner shadow, matte/milled interior fill,
/// and bottom specular catchlight lip) paired with an optional theme-aware focus ring.
/// Used across search bars, prompt composers, and hex/parameter input fields so sunken
/// wells always read cleanly opposite elevated cards and keycaps.
public struct PurahRecessedWellModifier: ViewModifier {
    public var cornerRadius: CGFloat?
    public var isFocused: Bool
    public var accentColor: Color?
    public var themePack: PurahThemePack?

    @Environment(\.colorScheme) private var colorScheme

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
        let radius = cornerRadius ?? CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let focusColor = (accentColor ?? tokens.primaryAccent).adaptiveInk(for: colorScheme)
        let isDark = tokens.isDark

        content
            .background(
                ZStack {
                    shape.fill(tokens.recessedWellFill)
                    if !isDark && !tokens.isNeumorphic {
                        shape.fill(Color.black.opacity(0.035))
                    }
                    if tokens.isNeumorphic {
                        // Deep stamped deboss: top + leading inner shadow band
                        VStack(spacing: 0) {
                            LinearGradient(
                                colors: [tokens.neumorphicDarkShadowColor.opacity(0.85), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 3.5)
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 0) {
                            LinearGradient(
                                colors: [tokens.neumorphicDarkShadowColor.opacity(0.75), Color.clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 3.5)
                            Spacer(minLength: 0)
                        }
                        // Bottom + trailing inner light bounce
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(
                                colors: [Color.clear, tokens.neumorphicLightShadowColor.opacity(0.82)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 3.0)
                        }
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(
                                colors: [Color.clear, tokens.neumorphicLightShadowColor.opacity(0.72)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 3.0)
                        }
                    } else if tokens.recessedInnerShadowStrength > 0.01 {
                        // Top inner cast shadow where light hits the upper rim of the well
                        LinearGradient(
                            stops: [
                                .init(color: tokens.recessedTopShadowColor, location: 0.0),
                                .init(color: tokens.recessedTopShadowColor.opacity(0.38), location: 0.28),
                                .init(color: Color.clear, location: 0.64)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            )
            .clipShape(shape)
            .overlay(
                ZStack {
                    if tokens.isNeumorphic {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        tokens.neumorphicDarkShadowColor.opacity(0.70),
                                        Color.clear,
                                        tokens.neumorphicLightShadowColor.opacity(0.85)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.8
                            )
                            .padding(0.4)
                    } else if tokens.recessedInnerShadowStrength > 0.01 {
                        // Top inner dark crease line under the upper bezel lip
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: [
                                        .init(color: tokens.recessedTopShadowColor.opacity(isDark ? 0.85 : 0.92), location: 0.0),
                                        .init(color: Color.clear, location: 0.24)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .padding(0.4)

                        // Bottom specular catchlight lip catching downward studio light
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: [
                                        .init(color: Color.clear, location: 0.0),
                                        .init(color: Color.clear, location: 0.62),
                                        .init(color: tokens.recessedBottomLipColor, location: 1.0)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .padding(0.4)
                    }

                    if tokens.borderStyle == .runeAccent {
                        // Inner Sheikah cyan conduit energy rim inside carved dark stone well
                        shape
                            .strokeBorder(
                                tokens.primaryAccent.opacity(isDark ? 0.28 : 0.22),
                                lineWidth: 0.95
                            )
                            .padding(1.1)
                    }

                    shape.strokeBorder(
                        isFocused
                            ? focusColor.opacity(isDark ? 0.72 : 0.62)
                            : tokens.hairlineBorder.opacity(isDark ? 0.85 : 0.90),
                        lineWidth: isFocused
                            ? max(1.1, tokens.geometry.borderWidth + 0.35)
                            : max(0.75, tokens.geometry.borderWidth)
                    )
                }
                .allowsHitTesting(false)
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
