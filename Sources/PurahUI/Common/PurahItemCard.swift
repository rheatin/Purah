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
                    shape.fill(baseFill(tokens: tokens))
                    shape.fill(stateTintFill(tokens: tokens))
                }
            )
            .overlay(
                shape.strokeBorder(
                    border(tokens: tokens),
                    lineWidth: isSelected
                        ? tokens.geometry.borderWidth + 0.6
                        : tokens.geometry.borderWidth
                )
            )
            .shadow(
                color: isDark ? .clear : Color.black.opacity(isHovered || isActive ? 0.07 : 0.025),
                radius: isHovered || isActive ? 4 : 1.5,
                x: 0,
                y: isHovered || isActive ? 1.5 : 0.5
            )
            .animation(PurahMotionPolicy.hover, value: isHovered)
            .animation(PurahMotionPolicy.hover, value: isActive)
    }

    private func baseFill(tokens: PurahSurfaceTokens) -> Color {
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
