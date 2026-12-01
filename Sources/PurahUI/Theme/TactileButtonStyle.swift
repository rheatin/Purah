// Sources/PurahUI/Theme/TactileButtonStyle.swift
import SwiftUI

public struct TactileButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1.0)
            .brightness(configuration.isPressed ? -0.04 : 0.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(PurahMotionPolicy.press, value: configuration.isPressed)
    }
}

public extension ButtonStyle where Self == TactileButtonStyle {
    static var tactile: TactileButtonStyle { TactileButtonStyle() }
}

/// Tactile elevated keycap button style: renders a physical top catchlight lip,
/// top light sheen, and crisp bottom contact shadow at rest, then physically
/// depresses (reducing specular lip and contact shadow) on press.
public struct TactileKeycapButtonStyle: ButtonStyle {
    public var cornerRadius: CGFloat?
    public var fillColor: Color?
    public var borderColor: Color?

    @Environment(\.colorScheme) private var colorScheme

    public init(
        cornerRadius: CGFloat? = nil,
        fillColor: Color? = nil,
        borderColor: Color? = nil
    ) {
        self.cornerRadius = cornerRadius
        self.fillColor = fillColor
        self.borderColor = borderColor
    }

    public func makeBody(configuration: Configuration) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let radius = cornerRadius ?? CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isPressed = configuration.isPressed
        let fill = fillColor ?? tokens.controlElevatedFill
        let seatFill = (tokens.isNeumorphic && fillColor != nil) ? tokens.controlElevatedFill : fill
        let stroke = borderColor ?? tokens.cardBorder
        let topLip = tokens.elevatedTopCatchlight
        let specularMult = isPressed ? 0.25 : 1.0
        let shadowMult = isPressed ? 0.25 : 1.0

        configuration.label
            .background(
                ZStack {
                    if tokens.isNeumorphic {
                        PurahNeumorphicSeatedShadowBackground(
                            shape: shape,
                            baseFill: seatFill,
                            isDark: tokens.isDark,
                            lightColor: tokens.neumorphicLightShadowColor,
                            darkColor: tokens.neumorphicDarkShadowColor,
                            isHovered: false,
                            isPressed: isPressed
                        )
                        if fillColor != nil {
                            shape.fill(fill)
                        }
                    } else {
                        shape.fill(fill)
                    }
                    PurahTopLightSheenOverlay(
                        strength: tokens.topLightSheenStrength * (isPressed ? 0.25 : 0.65),
                        isDark: tokens.isDark,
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
                            isDark: tokens.isDark,
                            lightColor: tokens.neumorphicLightShadowColor,
                            darkColor: tokens.neumorphicDarkShadowColor,
                            isPressed: isPressed
                        )
                    } else {
                        if tokens.elevatedSpecularStrength > 0.05 {
                            shape
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            topLip.opacity(specularMult),
                                            topLip.opacity(0.14 * specularMult),
                                            Color.clear
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.95
                                )
                                .padding(0.4)
                        }
                        shape.strokeBorder(stroke, lineWidth: min(1.0, max(0.75, tokens.geometry.borderWidth)))
                    }
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: tokens.isNeumorphic
                    ? .clear
                    : tokens.elevatedBottomContactShadow.opacity(shadowMult),
                radius: tokens.isNeumorphic ? 0 : (isPressed ? 0.5 : 1.6),
                x: 0,
                y: tokens.isNeumorphic ? 0 : (isPressed ? 0.3 : 1.0)
            )
            .offset(y: isPressed ? 0.6 : 0.0)
            .scaleEffect(isPressed ? 0.965 : 1.0)
            .animation(PurahMotionPolicy.press, value: isPressed)
    }
}

public extension ButtonStyle where Self == TactileKeycapButtonStyle {
    static var tactileKeycap: TactileKeycapButtonStyle { TactileKeycapButtonStyle() }
}
