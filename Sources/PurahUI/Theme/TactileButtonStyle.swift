// Sources/PurahUI/Theme/TactileButtonStyle.swift
import SwiftUI
import PurahCore

public struct TactileButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        TactileButtonBody(configuration: configuration)
    }
}

private extension View {
    @ViewBuilder
    func tactileOnHover(
        if enabled: Bool,
        action: @escaping (Bool) -> Void
    ) -> some View {
        if enabled {
            onHover(perform: action)
        } else {
            self
        }
    }
}

private struct TactileButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let kinematics = PurahSurfaceTokens(colorScheme: colorScheme).surfaceSpec.kinematics
        let isPressed = configuration.isPressed
        let hoverEnabled = kinematics.hoverScale != 1.0
        let scale: CGFloat = isPressed ? kinematics.pressScale : (isHovered ? kinematics.hoverScale : 1.0)

        configuration.label
            .scaleEffect(scale)
            .offset(
                x: isPressed ? kinematics.pressOffsetX : 0.0,
                y: isPressed ? kinematics.pressOffsetY : 0.0
            )
            .brightness(isPressed ? -0.04 : 0.0)
            .opacity(isPressed ? 0.92 : 1.0)
            .tactileOnHover(if: hoverEnabled) { isHovered = $0 }
            .animation(PurahMotionPolicy.press, value: isPressed)
            .animation(hoverEnabled ? PurahMotionPolicy.hover : nil, value: isHovered)
    }
}

public extension ButtonStyle where Self == TactileButtonStyle {
    static var tactile: TactileButtonStyle { TactileButtonStyle() }
}

/// Tactile elevated keycap button style driven completely by `tokens.surfaceSpec`
/// (`buttonOuterShadows`, `cardInnerShadows`, `buttonStrokes`, `kinematics`, and
/// `PurahSurfaceCustomChromeLayer`), with zero style-specific branching.
public struct TactileKeycapButtonStyle: ButtonStyle {
    public var cornerRadius: CGFloat?
    public var fillColor: Color?
    public var borderColor: Color?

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
        TactileKeycapButtonBody(
            configuration: configuration,
            cornerRadius: cornerRadius,
            fillColor: fillColor,
            borderColor: borderColor
        )
    }
}

private struct TactileKeycapButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let cornerRadius: CGFloat?
    let fillColor: Color?
    let borderColor: Color?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let spec = tokens.surfaceSpec
        let kinematics = spec.kinematics
        let radius = cornerRadius ?? CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isPressed = configuration.isPressed
        let fill = fillColor ?? tokens.controlElevatedFill
        let seatFill = fillColor != nil ? tokens.controlElevatedFill : fill
        let strokeOpacityMult: Double = isPressed
            ? 0.45
            : (isHovered ? min(1.6, 1.0 + kinematics.hoverBorderBoost) : 1.0)
        let shadowOpacityMult: Double = isPressed ? 0.22 : (isHovered ? 1.12 : 1.0)
        let shadowRadiusScale: CGFloat = isPressed ? 0.35 : (isHovered ? 1.15 : 1.0)
        let shadowOffsetScale: CGFloat = isPressed ? 0.35 : 1.0
        let scale: CGFloat = isPressed ? kinematics.pressScale : (isHovered ? kinematics.hoverScale : 1.0)
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .tactileButton)
        let hoverEnabled = kinematics.hoverScale != 1.0 || kinematics.hoverBorderBoost != 0

        configuration.label
            .background(
                ZStack {
                    PurahSeatedShadowStackBackground(
                        shape: shape,
                        baseFill: seatFill,
                        shadows: spec.buttonOuterShadows,
                        tokens: tokens,
                        accent: borderColor,
                        opacityMultiplier: shadowOpacityMult,
                        radiusScale: shadowRadiusScale,
                        offsetScale: shadowOffsetScale
                    )
                    if fillColor != nil {
                        shape.fill(fill)
                    }
                    if !replacesAll {
                        PurahTopLightSheenOverlay(
                            strength: spec.topLightSheenStrength * (isPressed ? 0.25 : 0.65),
                            isDark: tokens.isDark,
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
                        isHovered: isHovered,
                        isPressed: isPressed,
                        accentColor: borderColor ?? tokens.primaryAccent,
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
                            accent: borderColor,
                            invertForPressed: isPressed
                        )
                    }

                    PurahStrokeStackOverlay(
                        shape: shape,
                        strokes: spec.buttonStrokes,
                        slot: .tactileButton,
                        tokens: tokens,
                        accent: borderColor,
                        borderColorOverride: borderColor,
                        opacityMultiplier: strokeOpacityMult,
                        invertForPressed: isPressed
                    )

                    PurahSurfaceCustomChromeLayer(
                        tokens: tokens,
                        slot: .tactileButton,
                        placement: .overlay,
                        cornerRadius: radius,
                        isHovered: isHovered,
                        isPressed: isPressed,
                        accentColor: borderColor ?? tokens.primaryAccent,
                        surfaceFillHex: tokens.variant.controlElevatedFillHex
                    )
                    .clipShape(shape)
                }
                .allowsHitTesting(false)
            )
            .offset(
                x: isPressed ? kinematics.pressOffsetX : 0.0,
                y: isPressed ? kinematics.pressOffsetY : 0.0
            )
            .scaleEffect(scale)
            .tactileOnHover(if: hoverEnabled) { isHovered = $0 }
            .animation(PurahMotionPolicy.press, value: isPressed)
            .animation(hoverEnabled ? PurahMotionPolicy.hover : nil, value: isHovered)
    }
}

public extension ButtonStyle where Self == TactileKeycapButtonStyle {
    static var tactileKeycap: TactileKeycapButtonStyle { TactileKeycapButtonStyle() }
}
