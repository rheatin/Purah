// Sources/PurahUI/Common/PurahItemCard.swift
import SwiftUI

/// One framed row, shared by the Shelf, the Script Runway and the per-script
/// drawer card.
///
/// The three used to be three different styles: a Shelf row carried a liquid
/// card at rest, a Runway row was transparent until the pointer arrived, and
/// the hover glow was whatever each view had picked. The frame is now always
/// present — a row that only exists under the pointer is a row you cannot aim
/// at — and `isHovered` changes only its fill, border and glow.
///
/// Nothing scales or offsets. That is the whole point: the Shelf row used to
/// grow 1.5% on hover and the extra width pushed its frame past the card's
/// left edge.
public struct PurahItemCardModifier: ViewModifier {
    public var accent: Color
    public var isHovered: Bool
    /// Running, or otherwise occupied (a run in flight, a drop target).
    public var isActive: Bool
    public var isSelected: Bool
    public var cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var isDark: Bool { colorScheme == .dark }
    private var effectiveAccent: Color { accent.adaptiveInk(for: colorScheme) }

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let radius = cornerRadius == PurahItemRhythm.rowCornerRadius
            ? CGFloat(tokens.geometry.cardRadius)
            : cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        let glowRadius: CGFloat = tokens.glowEnabled
            ? max(3.0, 3.0 * CGFloat(tokens.glowStrength / 0.30))
            : 3.0

        content
            .background(
                Group {
                    if isDark && !reduceTransparency {
                        shape
                            .stroke(accent.opacity(isActive ? 0.45 : 0.34), lineWidth: 3)
                            .blur(radius: glowRadius)
                            .opacity(isHovered || isActive ? 1 : 0)
                    }
                }
            )
            .background(
                ZStack {
                    if tokens.isNeumorphic {
                        PurahNeumorphicSeatedShadowBackground(
                            shape: shape,
                            baseFill: baseFill(tokens: tokens),
                            isDark: isDark,
                            lightColor: tokens.neumorphicLightShadowColor,
                            darkColor: tokens.neumorphicDarkShadowColor,
                            isHovered: isHovered || isActive,
                            isPressed: false
                        )
                    } else {
                        shape.fill(baseFill(tokens: tokens))
                    }
                    shape.fill(stateTintFill(tokens: tokens))
                    PurahTopLightSheenOverlay(
                        strength: tokens.topLightSheenStrength * 0.55,
                        isDark: isDark,
                        backdropMode: tokens.backdropMode,
                        grainKind: tokens.grainKind
                    )
                    .clipShape(shape)
                }
            )
            .overlay(
                ZStack {
                    if tokens.isNeumorphic {
                        PurahNeumorphicInnerPillowOverlay(
                            shape: shape,
                            isDark: isDark,
                            lightColor: tokens.neumorphicLightShadowColor,
                            darkColor: tokens.neumorphicDarkShadowColor,
                            isPressed: false
                        )
                        if isSelected || isHovered || isActive {
                            shape.strokeBorder(
                                border(tokens: tokens),
                                lineWidth: isSelected ? 1.2 : 0.85
                            )
                        }
                    } else {
                        if tokens.elevatedSpecularStrength > 0.05 {
                            shape
                                .strokeBorder(
                                    LinearGradient(
                                        stops: tokens.borderStyle == .razorHairline
                                            ? [
                                                .init(color: tokens.elevatedTopCatchlight, location: 0.0),
                                                .init(color: tokens.elevatedTopCatchlight.opacity(0.20), location: 0.16),
                                                .init(color: Color.clear, location: 0.34)
                                            ]
                                            : [
                                                .init(color: tokens.elevatedTopCatchlight, location: 0.0),
                                                .init(color: tokens.elevatedTopCatchlight.opacity(0.15), location: 0.45),
                                                .init(color: Color.clear, location: 1.0)
                                            ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: tokens.borderStyle == .razorHairline ? 1.0 : 0.9
                                )
                                .padding(0.4)
                        }
                        PurahBottomContactBevelOverlay(
                            shape: shape,
                            shadowColor: tokens.elevatedBottomContactShadow.opacity(
                                tokens.borderStyle == .razorHairline
                                    ? (isDark ? 0.92 : 0.72)
                                    : (isDark ? 0.80 : 0.60)
                            ),
                            lineWidth: 1.0
                        )
                        .padding(0.35)
                        shape.strokeBorder(
                            border(tokens: tokens),
                            lineWidth: isSelected
                                ? tokens.geometry.borderWidth + 0.6
                                : tokens.geometry.borderWidth
                        )
                    }
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: tokens.isNeumorphic
                    ? .clear
                    : (isHovered || isActive
                        ? tokens.elevatedBottomContactShadow.opacity(isDark ? 1.15 : 1.35)
                        : tokens.elevatedBottomContactShadow.opacity(isDark ? 0.72 : 0.78)),
                radius: tokens.isNeumorphic ? 0 : (isHovered || isActive ? 4.2 : 2.0),
                x: 0,
                y: tokens.isNeumorphic ? 0 : (isHovered || isActive ? 1.6 : 0.9)
            )
            .animation(PurahMotionPolicy.hover, value: isHovered)
            .animation(PurahMotionPolicy.hover, value: isActive)
    }

    private func baseFill(tokens: PurahSurfaceTokens) -> Color {
        if tokens.isNeumorphic {
            return tokens.cardFill
        }
        if isDark {
            return tokens.materialPreset == .liquidGlass
                ? Color.primary.opacity(0.035)
                : tokens.controlFill
        } else {
            return isHovered ? tokens.controlElevatedFill : tokens.cardFill
        }
    }

    private func stateTintFill(tokens: PurahSurfaceTokens) -> Color {
        if isDark {
            if isSelected { return accent.opacity(0.20) }
            if isActive { return accent.opacity(0.14) }
            if isHovered { return accent.opacity(0.09) }
            return .clear
        } else {
            if isSelected { return effectiveAccent.opacity(0.13) }
            if isActive { return effectiveAccent.opacity(0.09) }
            return .clear
        }
    }

    private func border(tokens: PurahSurfaceTokens) -> Color {
        if isDark {
            if isSelected { return accent }
            if isActive { return accent.opacity(0.40) }
            if isHovered { return accent.opacity(0.55) }
            return tokens.cardBorder
        } else {
            if isSelected { return effectiveAccent.opacity(0.75) }
            if isActive { return effectiveAccent.opacity(0.42) }
            if isHovered { return effectiveAccent.opacity(0.48) }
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
