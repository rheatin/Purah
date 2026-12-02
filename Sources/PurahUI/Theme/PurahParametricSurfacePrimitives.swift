// Sources/PurahUI/Theme/PurahParametricSurfacePrimitives.swift
import SwiftUI
import PurahCore

// MARK: - Chrome Override Policy Helper

@MainActor
public enum PurahSurfaceChromePolicy {
    public static func activeChromeMode(
        tokens: PurahSurfaceTokens,
        slot: PurahThemeSurfaceSlot
    ) -> PurahThemeChromeOverrideMode? {
        guard let binding = tokens.surfaceSpec.renderer,
              let renderer = ThemeRendererRegistry.shared.renderer(for: binding.rendererId),
              renderer.rendersCustomChrome(for: slot) else {
            return nil
        }
        return binding.chromeMode(for: slot)
    }

    public static func skipsParametricStrokes(
        tokens: PurahSurfaceTokens,
        slot: PurahThemeSurfaceSlot
    ) -> Bool {
        guard let mode = activeChromeMode(tokens: tokens, slot: slot) else {
            return false
        }
        return mode == .replaceStroke || mode == .replaceAll
    }

    public static func replacesAllChrome(
        tokens: PurahSurfaceTokens,
        slot: PurahThemeSurfaceSlot
    ) -> Bool {
        activeChromeMode(tokens: tokens, slot: slot) == .replaceAll
    }
}

// MARK: - Parametric Shadow & Stroke Color Resolution

public enum PurahParametricColorResolver {
    public static func shadowColor(
        for layer: PurahShadowLayerSpec,
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        opacityMultiplier: Double = 1.0,
        isInnerShadow: Bool = false
    ) -> Color {
        let clampedMult = max(0.0, opacityMultiplier)
        let isHardOffset = layer.radius <= 0.01

        switch layer.colorRole {
        case .ambientDark:
            let base: Color
            if tokens.isDark {
                base = Color.black
            } else if tokens.surfaceSpec.backdropMode == .opaqueMatte {
                base = tokens.surfaceSpec.recessedFillStyle == .tintedSameSurface
                    ? Color(hex: "#9EA7B8")
                    : Color(hex: "#524634")
            } else {
                base = Color.black
            }
            let polarityFactor: Double
            if isHardOffset {
                polarityFactor = 1.0
            } else if isInnerShadow {
                polarityFactor = tokens.isDark ? 1.0 : 0.62
            } else {
                polarityFactor = tokens.isDark ? 1.15 : 0.60
            }
            let alpha = min(1.0, layer.opacity * polarityFactor * clampedMult)
            return base.opacity(alpha)

        case .specularLight:
            let base = Color(hex: tokens.variant.specularBorderHex)
            let polarityFactor: Double
            if isHardOffset {
                polarityFactor = 1.0
            } else if isInnerShadow {
                polarityFactor = tokens.isDark ? 0.16 : 0.94
            } else {
                polarityFactor = tokens.isDark ? 0.12 : 0.92
            }
            let alpha = min(1.0, layer.opacity * polarityFactor * clampedMult)
            return base.opacity(alpha)

        case .primaryInk:
            let alpha = min(1.0, layer.opacity * clampedMult)
            return Color(hex: tokens.variant.primaryInkHex).opacity(alpha)

        case .accent:
            let alpha = min(1.0, layer.opacity * clampedMult)
            return (accent ?? tokens.primaryAccent).opacity(alpha)

        case .customHex:
            let alpha = min(1.0, layer.opacity * clampedMult)
            return Color(hex: layer.customHex ?? "#000000").opacity(alpha)
        }
    }

    public static func strokeBaseColor(
        for pass: PurahStrokePassSpec,
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        borderColorOverride: Color? = nil
    ) -> Color {
        switch pass.colorRole {
        case .border:
            return borderColorOverride ?? tokens.hairlineBorder
        case .specularWhite:
            return Color(hex: tokens.variant.specularBorderHex)
                .opacity(tokens.variant.specularBorderOpacity)
        case .primaryInk:
            return Color(hex: tokens.variant.primaryInkHex)
        case .accent:
            return accent ?? tokens.primaryAccent
        case .customHex:
            return Color(hex: pass.customHex ?? "#000000")
        }
    }

    public static func pillowDarkCounterColor(tokens: PurahSurfaceTokens) -> Color {
        if tokens.isDark {
            return Color.black.opacity(0.68)
        }
        return Color(hex: "#B5BDCB").opacity(0.62)
    }

    public static func pillowLightCounterColor(tokens: PurahSurfaceTokens) -> Color {
        if tokens.isDark {
            return Color(hex: tokens.variant.specularBorderHex).opacity(0.14)
        }
        return Color(hex: tokens.variant.specularBorderHex).opacity(0.92)
    }
}

// MARK: - Parametric Outer Shadow Stack Modifier

/// Applies an arbitrary ordered array of `PurahShadowLayerSpec` shadows to a view.
/// Cleanly renders single ambient drop shadows, stacked contact+ambient shadows,
/// and crisp zero-blur hard offset shadows (`radius == 0`) without style flags.
public struct PurahOuterShadowStackModifier: ViewModifier {
    public let shadows: [PurahShadowLayerSpec]
    public let tokens: PurahSurfaceTokens
    public let accent: Color?
    public let opacityMultiplier: Double
    public let radiusScale: CGFloat
    public let offsetScale: CGFloat

    public init(
        shadows: [PurahShadowLayerSpec],
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        opacityMultiplier: Double = 1.0,
        radiusScale: CGFloat = 1.0,
        offsetScale: CGFloat = 1.0
    ) {
        self.shadows = shadows
        self.tokens = tokens
        self.accent = accent
        self.opacityMultiplier = opacityMultiplier
        self.radiusScale = radiusScale
        self.offsetScale = offsetScale
    }

    public func body(content: Content) -> some View {
        applyShadows(to: AnyView(content), index: 0)
    }

    private func applyShadows(to view: AnyView, index: Int) -> AnyView {
        guard index < shadows.count else { return view }
        let layer = shadows[index]
        guard layer.opacity > 0.001, opacityMultiplier > 0.001 else {
            return applyShadows(to: view, index: index + 1)
        }
        let color = PurahParametricColorResolver.shadowColor(
            for: layer,
            tokens: tokens,
            accent: accent,
            opacityMultiplier: opacityMultiplier,
            isInnerShadow: false
        )
        let resolvedRadius = layer.radius <= 0.01 ? 0 : max(0, layer.radius * radiusScale)
        let shadowed = AnyView(
            view.shadow(
                color: color,
                radius: resolvedRadius,
                x: layer.x * offsetScale,
                y: layer.y * offsetScale
            )
        )
        return applyShadows(to: shadowed, index: index + 1)
    }
}

public extension View {
    func purahOuterShadowStack(
        _ shadows: [PurahShadowLayerSpec],
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        opacityMultiplier: Double = 1.0,
        radiusScale: CGFloat = 1.0,
        offsetScale: CGFloat = 1.0
    ) -> some View {
        modifier(
            PurahOuterShadowStackModifier(
                shadows: shadows,
                tokens: tokens,
                accent: accent,
                opacityMultiplier: opacityMultiplier,
                radiusScale: radiusScale,
                offsetScale: offsetScale
            )
        )
    }
}

// MARK: - Zero-Clip Independent Sibling Outer Shadow Background

/// Renders a shape fill together with any outer shadow layers as **independent sibling
/// shape fills** inside a `ZStack` (never chained `.shadow().shadow()`), so opposing
/// light + dark pillow shadows (such as `tactileStudio`) never cast shadows onto each
/// other and hard zero-blur offset shadows render crisply with zero muddying.
public struct PurahSeatedShadowStackBackground<S: Shape>: View {
    public let shape: S
    public let baseFill: Color
    public let shadows: [PurahShadowLayerSpec]
    public let tokens: PurahSurfaceTokens
    public let accent: Color?
    public let opacityMultiplier: Double
    public let radiusScale: CGFloat
    public let offsetScale: CGFloat

    public init(
        shape: S,
        baseFill: Color,
        shadows: [PurahShadowLayerSpec],
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        opacityMultiplier: Double = 1.0,
        radiusScale: CGFloat = 1.0,
        offsetScale: CGFloat = 1.0
    ) {
        self.shape = shape
        self.baseFill = baseFill
        self.shadows = shadows
        self.tokens = tokens
        self.accent = accent
        self.opacityMultiplier = opacityMultiplier
        self.radiusScale = radiusScale
        self.offsetScale = offsetScale
    }

    public var body: some View {
        ZStack {
            if shadows.isEmpty || opacityMultiplier <= 0.001 {
                shape.fill(baseFill)
            } else {
                ForEach(Array(shadows.enumerated()), id: \.offset) { _, layer in
                    if layer.opacity > 0.001 {
                        let color = PurahParametricColorResolver.shadowColor(
                            for: layer,
                            tokens: tokens,
                            accent: accent,
                            opacityMultiplier: opacityMultiplier,
                            isInnerShadow: false
                        )
                        let resolvedRadius = layer.radius <= 0.01 ? 0 : max(0, layer.radius * radiusScale)
                        shape
                            .fill(baseFill)
                            .shadow(
                                color: color,
                                radius: resolvedRadius,
                                x: layer.x * offsetScale,
                                y: layer.y * offsetScale
                            )
                    }
                }
                shape.fill(baseFill)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Parametric Inner Shadow Stack Overlay

/// Renders an ordered stack of `[PurahShadowLayerSpec]` strictly inside `shape`
/// (clipped to `shape`, zero hit-testing). Handles recessed cutout shadows,
/// dual opposing pillow inner cushions, and hard zero-blur inner offsets cleanly.
public struct PurahInnerShadowStackOverlay<S: Shape>: View {
    public let shape: S
    public let shadows: [PurahShadowLayerSpec]
    public let tokens: PurahSurfaceTokens
    public let accent: Color?
    public let opacityMultiplier: Double
    public let invertForPressed: Bool

    public init(
        shape: S,
        shadows: [PurahShadowLayerSpec],
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        opacityMultiplier: Double = 1.0,
        invertForPressed: Bool = false
    ) {
        self.shape = shape
        self.shadows = shadows
        self.tokens = tokens
        self.accent = accent
        self.opacityMultiplier = opacityMultiplier
        self.invertForPressed = invertForPressed
    }

    public var body: some View {
        if !shadows.isEmpty && opacityMultiplier > 0.001 {
            ZStack {
                ForEach(Array(shadows.enumerated()), id: \.offset) { _, layer in
                    if layer.opacity > 0.001 {
                        innerShadowLayer(layer)
                    }
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func innerShadowLayer(_ layer: PurahShadowLayerSpec) -> some View {
        let ox = invertForPressed ? -layer.x : layer.x
        let oy = invertForPressed ? -layer.y : layer.y
        let color = PurahParametricColorResolver.shadowColor(
            for: layer,
            tokens: tokens,
            accent: accent,
            opacityMultiplier: opacityMultiplier,
            isInnerShadow: true
        )

        if layer.radius <= 0.01 {
            // Hard crisp inner offset border without Gaussian blur
            let strokeWidth = max(1.5, hypot(ox, oy) * 1.6)
            shape
                .stroke(color, lineWidth: strokeWidth)
                .padding(-strokeWidth * 0.5)
                .offset(x: ox, y: oy)
        } else {
            // Soft directional inner cushion/cutout: outer stroke pushed inward strictly
            // along (ox, oy) so opposite edges receive zero stray bleed.
            let strokeWidth = max(3.5, min(layer.radius * 1.45, 11.0))
            let blurRadius = max(0.8, min(layer.radius * 0.52, 4.5))
            let pushX = ox * (layer.radius >= 5.0 ? 1.85 : 1.15)
            let pushY = oy * (layer.radius >= 5.0 ? 1.85 : 1.15)
            shape
                .stroke(color, lineWidth: strokeWidth)
                .padding(-strokeWidth * 0.48)
                .offset(x: pushX, y: pushY)
                .blur(radius: blurRadius)
        }
    }
}

// MARK: - Parametric Stroke Stack Overlay

/// Renders an ordered stack of `[PurahStrokePassSpec]` over any `InsettableShape`
/// (`RoundedRectangle`, `UnevenRoundedRectangle` / `PurahDrawerShape`, `Capsule`, etc.).
/// Automatically honors `tokens.surfaceSpec.renderer?.chromeModes[slot]` — skipping
/// parametric strokes when an active registered renderer declares `.replaceStroke` or `.replaceAll`.
public struct PurahStrokeStackOverlay<S: InsettableShape>: View {
    public let shape: S
    public let strokes: [PurahStrokePassSpec]
    public let slot: PurahThemeSurfaceSlot
    public let tokens: PurahSurfaceTokens
    public let accent: Color?
    public let borderColorOverride: Color?
    public let borderWidthBoost: CGFloat
    public let opacityMultiplier: Double
    public let invertForPressed: Bool

    public init(
        shape: S,
        strokes: [PurahStrokePassSpec],
        slot: PurahThemeSurfaceSlot,
        tokens: PurahSurfaceTokens,
        accent: Color? = nil,
        borderColorOverride: Color? = nil,
        borderWidthBoost: CGFloat = 0.0,
        opacityMultiplier: Double = 1.0,
        invertForPressed: Bool = false
    ) {
        self.shape = shape
        self.strokes = strokes
        self.slot = slot
        self.tokens = tokens
        self.accent = accent
        self.borderColorOverride = borderColorOverride
        self.borderWidthBoost = borderWidthBoost
        self.opacityMultiplier = opacityMultiplier
        self.invertForPressed = invertForPressed
    }

    public var body: some View {
        if !strokes.isEmpty,
           !PurahSurfaceChromePolicy.skipsParametricStrokes(tokens: tokens, slot: slot) {
            ZStack {
                ForEach(Array(strokes.enumerated()), id: \.offset) { _, pass in
                    if pass.width > 0.001 && (pass.primaryOpacity > 0.001 || pass.secondaryOpacity > 0.001) {
                        strokePassView(pass)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func strokePassView(_ pass: PurahStrokePassSpec) -> some View {
        let resolvedWidth = pass.colorRole == .border
            ? max(0.4, pass.width + borderWidthBoost)
            : pass.width
        let gradient = strokeStyleGradient(for: pass)

        if pass.dashPattern.isEmpty {
            shape
                .strokeBorder(gradient, lineWidth: resolvedWidth)
                .padding(pass.inset)
        } else {
            shape
                .inset(by: resolvedWidth * 0.5)
                .stroke(
                    gradient,
                    style: StrokeStyle(
                        lineWidth: resolvedWidth,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: pass.dashPattern
                    )
                )
                .padding(pass.inset)
        }
    }

    private func strokeStyleGradient(for pass: PurahStrokePassSpec) -> LinearGradient {
        let mult = max(0.0, opacityMultiplier)
        let baseColor = PurahParametricColorResolver.strokeBaseColor(
            for: pass,
            tokens: tokens,
            accent: accent,
            borderColorOverride: borderColorOverride
        )
        let crispness = tokens.surfaceSpec.sheenSpecularCrispness

        switch pass.gradientMode {
        case .uniform:
            let alpha = min(1.0, pass.primaryOpacity * mult)
            let c = baseColor.opacity(alpha)
            return LinearGradient(colors: [c, c], startPoint: .top, endPoint: .bottom)

        case .topDownSpecular:
            let topAlpha = min(1.0, pass.primaryOpacity * mult)
            let bottomAlpha = min(1.0, pass.secondaryOpacity * mult)
            let midLocation: CGFloat = crispness >= 0.72 ? 0.16 : 0.42
            let midFactor: Double = crispness >= 0.72 ? 0.22 : 0.25
            let endLocation: CGFloat = (bottomAlpha > 0.001 || crispness < 0.72) ? 1.0 : 0.34
            return LinearGradient(
                stops: [
                    .init(color: baseColor.opacity(topAlpha), location: 0.0),
                    .init(color: baseColor.opacity(topAlpha * midFactor), location: midLocation),
                    .init(
                        color: bottomAlpha > 0.001 ? baseColor.opacity(bottomAlpha) : Color.clear,
                        location: endLocation
                    )
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        case .diagonalPillow:
            let lightSide: Color
            let darkSide: Color
            if pass.colorRole == .specularWhite {
                lightSide = PurahParametricColorResolver.pillowLightCounterColor(tokens: tokens)
                    .opacity(min(1.0, pass.primaryOpacity * mult))
                darkSide = PurahParametricColorResolver.pillowDarkCounterColor(tokens: tokens)
                    .opacity(min(1.0, pass.secondaryOpacity * mult))
            } else {
                lightSide = baseColor.opacity(min(1.0, pass.primaryOpacity * mult))
                darkSide = baseColor.opacity(min(1.0, pass.secondaryOpacity * mult))
            }
            let startColor = invertForPressed ? darkSide : lightSide
            let endColor = invertForPressed ? lightSide : darkSide
            return LinearGradient(
                colors: [startColor, Color.clear, endColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        case .topBottomContact:
            let topAlpha = min(1.0, pass.primaryOpacity * mult)
            let bottomAlpha = min(1.0, pass.secondaryOpacity * mult)
            let contactColor: Color
            if pass.colorRole == .primaryInk {
                // Contact shadow bevel along bottom rim: dark ink on light surfaces, true black on dark surfaces.
                let inkBase = tokens.isDark ? Color.black : Color(hex: tokens.variant.primaryInkHex)
                let polarityScale: Double = tokens.isDark ? 0.90 : 0.55
                contactColor = inkBase.opacity(min(1.0, bottomAlpha * polarityScale))
            } else if pass.colorRole == .specularWhite {
                // Bottom specular catchlight lip (e.g. recessed well floor edge)
                let polarityScale: Double = tokens.isDark ? 0.36 : 0.92
                contactColor = Color(hex: tokens.variant.specularBorderHex)
                    .opacity(min(1.0, bottomAlpha * polarityScale))
            } else {
                contactColor = baseColor.opacity(bottomAlpha)
            }
            return LinearGradient(
                stops: [
                    .init(color: topAlpha > 0.001 ? baseColor.opacity(topAlpha) : Color.clear, location: 0.0),
                    .init(color: Color.clear, location: 0.70),
                    .init(color: contactColor, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}
