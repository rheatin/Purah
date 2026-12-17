// Sources/PurahUI/Theme/LiquidGlassModifier.swift
import SwiftUI
import AppKit
import PurahCore

// MARK: - Chromatic Harmony Color Helper
private final class ColorHarmonicCache: @unchecked Sendable {
    static let shared = ColorHarmonicCache()
    private var cache: [Color: Color] = [:]
    private let lock = NSLock()

    func harmonic(for color: Color) -> Color {
        lock.lock()
        defer { lock.unlock() }
        if let existing = cache[color] {
            return existing
        }
        let nsColor = NSColor(color)
        guard let rgb = nsColor.usingColorSpace(.sRGB) else {
            let fallback = color.opacity(0.85)
            cache[color] = fallback
            return fallback
        }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        // Hue clockwise harmonic offset of approx +35 degrees (0.10 in 0.0 to 1.0 range)
        let shiftedHue = (h + 0.10).truncatingRemainder(dividingBy: 1.0)
        let adjustedSat = min(max(s * 0.90, 0.45), 0.95)
        let adjustedBri = min(max(b * 0.95, 0.55), 1.0)

        let result = Color(
            hue: Double(shiftedHue),
            saturation: Double(adjustedSat),
            brightness: Double(adjustedBri),
            opacity: Double(a)
        )
        cache[color] = result
        return result
    }
}

public extension Color {
    /// Computes secondary harmonic aurora tint based on HSB resonant offset (+35 deg) with fast caching
    func harmonicSecondary() -> Color {
        ColorHarmonicCache.shared.harmonic(for: self)
    }
}

// MARK: - Guaranteed Active Behind-Window Blur Backdrop
/// Click-through `NSVisualEffectView` configured for `.behindWindow` + `.active`
/// at full `alphaValue = 1.0`.
internal final class PassThroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

internal struct PurahActiveBlurBackdropView: NSViewRepresentable {
    let colorScheme: ColorScheme

    static func makeConfiguredView(colorScheme: ColorScheme) -> PassThroughVisualEffectView {
        let view = PassThroughVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = .hudWindow
        view.isEmphasized = false
        view.alphaValue = 1.0
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func makeNSView(context: Context) -> PassThroughVisualEffectView {
        Self.makeConfiguredView(colorScheme: colorScheme)
    }

    func updateNSView(_ view: PassThroughVisualEffectView, context: Context) {
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if view.appearance?.name != targetAppearance?.name {
            view.appearance = targetAppearance
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PassThroughVisualEffectView,
        context: Context
    ) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

// MARK: - Unified Parametric Menu Surface

public enum PurahMenuBackdropPlacement: Sendable {
    case withinWindow
    case behindWindow
}

internal struct PurahMenuBlurBackdropView: NSViewRepresentable {
    let colorScheme: ColorScheme
    let placement: PurahMenuBackdropPlacement

    static func makeConfiguredView(
        colorScheme: ColorScheme,
        placement: PurahMenuBackdropPlacement
    ) -> PassThroughVisualEffectView {
        let view = PassThroughVisualEffectView()
        view.blendingMode = (placement == .behindWindow ? .behindWindow : .withinWindow)
        view.state = .active
        view.material = .menu
        view.isEmphasized = false
        view.alphaValue = 1.0
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func makeNSView(context: Context) -> PassThroughVisualEffectView {
        Self.makeConfiguredView(colorScheme: colorScheme, placement: placement)
    }

    func updateNSView(_ view: PassThroughVisualEffectView, context: Context) {
        let targetBlending: NSVisualEffectView.BlendingMode =
            (placement == .behindWindow ? .behindWindow : .withinWindow)
        if view.blendingMode != targetBlending {
            view.blendingMode = targetBlending
        }
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if view.appearance?.name != targetAppearance?.name {
            view.appearance = targetAppearance
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PassThroughVisualEffectView,
        context: Context
    ) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }
}

public struct PurahMenuSurfaceBackground<S: InsettableShape>: View {
    public let shape: S
    public let tokens: PurahSurfaceTokens
    public let placement: PurahMenuBackdropPlacement
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        shape: S,
        tokens: PurahSurfaceTokens,
        placement: PurahMenuBackdropPlacement = .withinWindow
    ) {
        self.shape = shape
        self.tokens = tokens
        self.placement = placement
    }

    /// Resolves the tinted veil opacity layered over `NSVisualEffectView` for
    /// floating menus. In-window popups (`placement == .withinWindow`) paint
    /// directly over drawer text inside non-opaque `NSPanel`s, so they need a
    /// high-opacity backing to prevent underlying text from bleeding through.
    internal static func backdropVeilOpacity(
        backdropMode: PurahThemeBackdropMode,
        placement: PurahMenuBackdropPlacement,
        isDark: Bool,
        cardFillOpacity: Double
    ) -> Double {
        switch backdropMode {
        case .hudGlass:
            switch placement {
            case .withinWindow:
                return isDark ? 0.95 : 0.97
            case .behindWindow:
                return isDark ? 0.10 : 0.14
            }
        case .frostedMaterial:
            switch placement {
            case .withinWindow:
                return max(cardFillOpacity, 0.95)
            case .behindWindow:
                return max(cardFillOpacity, 0.78)
            }
        case .opaqueMatte:
            return 1.0
        }
    }

    public var body: some View {
        ZStack {
            if reduceTransparency {
                shape.fill(tokens.surface1)
                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: CGFloat(tokens.geometry.borderWidth)
                )
            } else {
                switch tokens.surfaceSpec.backdropMode {
                case .hudGlass:
                    let glassVeilOpacity = Self.backdropVeilOpacity(
                        backdropMode: .hudGlass,
                        placement: placement,
                        isDark: tokens.isDark,
                        cardFillOpacity: tokens.variant.cardFillOpacity
                    )
                    ZStack {
                        PurahMenuBlurBackdropView(
                            colorScheme: tokens.colorScheme,
                            placement: placement
                        )
                        .allowsHitTesting(false)
                        Rectangle()
                            .fill(Color(hex: tokens.variant.drawerFillHex).opacity(glassVeilOpacity))
                            .allowsHitTesting(false)
                        PurahTopLightSheenOverlay(
                            strength: tokens.surfaceSpec.topLightSheenStrength * 0.48,
                            isDark: tokens.isDark,
                            backdropMode: .hudGlass,
                            crispness: tokens.surfaceSpec.sheenSpecularCrispness
                        )
                    }
                    .clipShape(shape)

                    PurahStrokeStackOverlay(
                        shape: shape,
                        strokes: tokens.surfaceSpec.cardStrokes,
                        slot: .elevatedCard,
                        tokens: tokens,
                        accent: tokens.primaryAccent
                    )

                case .frostedMaterial:
                    let frostedVeilOpacity = Self.backdropVeilOpacity(
                        backdropMode: .frostedMaterial,
                        placement: placement,
                        isDark: tokens.isDark,
                        cardFillOpacity: tokens.variant.cardFillOpacity
                    )
                    ZStack {
                        Rectangle()
                            .fill(.regularMaterial)
                            .allowsHitTesting(false)
                        Rectangle()
                            .fill(
                                Color(hex: tokens.variant.cardFillHex)
                                    .opacity(frostedVeilOpacity)
                            )
                            .allowsHitTesting(false)
                        PurahTopLightSheenOverlay(
                            strength: tokens.surfaceSpec.topLightSheenStrength * 0.24,
                            isDark: tokens.isDark,
                            backdropMode: .frostedMaterial,
                            crispness: tokens.surfaceSpec.sheenSpecularCrispness
                        )
                        PurahMaterialGrainOverlay(
                            texture: tokens.surfaceSpec.texture,
                            themeId: tokens.themeId,
                            isDark: tokens.isDark,
                            intensityScale: 0.25
                        )
                        .opacity(0.25)
                    }
                    .clipShape(shape)

                    PurahStrokeStackOverlay(
                        shape: shape,
                        strokes: tokens.surfaceSpec.cardStrokes,
                        slot: .elevatedCard,
                        tokens: tokens,
                        accent: tokens.primaryAccent
                    )

                case .opaqueMatte:
                    ZStack {
                        Rectangle()
                            .fill(tokens.surface1)
                            .allowsHitTesting(false)
                        Rectangle()
                            .fill(tokens.cardFill)
                            .allowsHitTesting(false)
                        PurahTopLightSheenOverlay(
                            strength: tokens.surfaceSpec.topLightSheenStrength * 0.16,
                            isDark: tokens.isDark,
                            backdropMode: .opaqueMatte,
                            crispness: tokens.surfaceSpec.sheenSpecularCrispness
                        )
                        PurahMaterialGrainOverlay(
                            texture: tokens.surfaceSpec.texture,
                            themeId: tokens.themeId,
                            isDark: tokens.isDark,
                            intensityScale: 0.25
                        )
                        .opacity(0.25)
                    }
                    .clipShape(shape)

                    shape
                        .inset(by: 0.5)
                        .strokeBorder(
                            LinearGradient(
                                colors: [tokens.innerSpecularBorder.opacity(0.40), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                    shape.strokeBorder(
                        tokens.cardBorder,
                        lineWidth: CGFloat(tokens.geometry.borderWidth)
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Unified Parametric Drawer Background Modifier
public struct LiquidDrawerBackgroundModifier: ViewModifier {
    public let shape: UnevenRoundedRectangle
    public let accentColor: Color
    public let includesOuterShadow: Bool
    public let edge: ScreenEdge?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(
        shape: UnevenRoundedRectangle,
        accentColor: Color,
        includesOuterShadow: Bool = true,
        edge: ScreenEdge? = nil
    ) {
        self.shape = shape
        self.accentColor = accentColor
        self.includesOuterShadow = includesOuterShadow
        self.edge = edge
    }

    private var inferredEdge: ScreenEdge? {
        let r = shape.cornerRadii
        if r.topTrailing == 0 && r.bottomTrailing == 0 && (r.topLeading > 0 || r.bottomLeading > 0) {
            return .right
        }
        if r.topLeading == 0 && r.bottomLeading == 0 && (r.topTrailing > 0 || r.bottomTrailing > 0) {
            return .left
        }
        return nil
    }

    private var inferredCornerRadius: CGFloat {
        let r = shape.cornerRadii
        return max(max(r.topLeading, r.topTrailing), max(r.bottomLeading, r.bottomTrailing))
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let resolvedEdge = edge ?? inferredEdge
        let card = content
            .background(
                auroraBackground(tokens: tokens, edge: resolvedEdge)
            )
            .clipShape(shape)
            .contentShape(shape)
            .overlay(
                rimOverlay(for: tokens, edge: resolvedEdge)
            )

        if includesOuterShadow {
            let silhouetteFill = Color(hex: tokens.variant.drawerFillHex)
                .opacity(tokens.variant.drawerFillOpacity)
            card.background {
                PurahSeatedShadowStackBackground(
                    shape: shape,
                    baseFill: silhouetteFill,
                    shadows: tokens.surfaceSpec.drawerOuterShadows,
                    tokens: tokens,
                    accent: accentColor
                )
            }
        } else {
            card
        }
    }

    @ViewBuilder
    private func auroraBackground(tokens: PurahSurfaceTokens, edge: ScreenEdge?) -> some View {
        let isDark = tokens.isDark
        let secondary = accentColor.harmonicSecondary()
        let variant = tokens.variant
        let spec = tokens.surfaceSpec
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .drawerContainer)

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface0)
            } else {
                switch spec.backdropMode {
                case .hudGlass:
                    PurahActiveBlurBackdropView(colorScheme: tokens.colorScheme)
                        .allowsHitTesting(false)
                    Rectangle()
                        .fill(Color(hex: variant.drawerFillHex).opacity(tokens.drawerHudTintOpacity))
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
                            .init(color: accentColor.opacity(isDark ? 0.12 : 0.048), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.065 : 0.025), location: 0.65),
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
                        isDark: isDark
                    )
                }
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .drawerContainer,
                placement: .underlay,
                cornerRadius: inferredCornerRadius,
                edge: edge,
                accentColor: accentColor,
                surfaceFillHex: variant.drawerFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
        }
    }

    @ViewBuilder
    private func rimOverlay(for tokens: PurahSurfaceTokens, edge: ScreenEdge?) -> some View {
        ZStack {
            if reduceTransparency {
                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: CGFloat(tokens.geometry.borderWidth)
                )
            } else {
                PurahStrokeStackOverlay(
                    shape: shape,
                    strokes: tokens.surfaceSpec.drawerStrokes,
                    slot: .drawerContainer,
                    tokens: tokens,
                    accent: accentColor
                )
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .drawerContainer,
                placement: .overlay,
                cornerRadius: inferredCornerRadius,
                edge: edge,
                accentColor: tokens.primaryAccent,
                surfaceFillHex: tokens.variant.drawerFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
            .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Unified Parametric Card Modifier
public struct LiquidCardBackgroundModifier: ViewModifier {
    public let cornerRadius: CGFloat?
    public let strokeColor: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(cornerRadius: CGFloat? = nil, strokeColor: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.strokeColor = strokeColor
    }

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let radius = cornerRadius ?? CGFloat(tokens.geometry.cardRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accent = strokeColor ?? Color.accentColor

        content
            .background(
                auroraCardBackground(accent: accent, tokens: tokens, radius: radius)
                    .clipShape(shape)
            )
            .overlay(
                cardRimOverlay(for: tokens, shape: shape, radius: radius, accent: accent)
            )
            .background {
                if !reduceTransparency && !tokens.surfaceSpec.cardOuterShadows.isEmpty {
                    PurahSeatedShadowStackBackground(
                        shape: shape,
                        baseFill: tokens.cardFill,
                        shadows: tokens.surfaceSpec.cardOuterShadows,
                        tokens: tokens,
                        accent: accent
                    )
                }
            }
    }

    @ViewBuilder
    private func auroraCardBackground(
        accent: Color,
        tokens: PurahSurfaceTokens,
        radius: CGFloat
    ) -> some View {
        let isDark = tokens.isDark
        let secondary = accent.harmonicSecondary()
        let spec = tokens.surfaceSpec
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .elevatedCard)

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface1)
            } else {
                Rectangle()
                    .fill(tokens.cardFill)
                    .allowsHitTesting(false)

                if tokens.auroraEnabled && !replacesAll {
                    LinearGradient(
                        stops: [
                            .init(color: accent.opacity(isDark ? 0.11 : 0.045), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.065 : 0.025), location: 0.70),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(min(max(tokens.auroraStrength / 0.42, 0.0), 1.5))
                    .allowsHitTesting(false)
                }

                if !replacesAll {
                    PurahTopLightSheenOverlay(
                        strength: spec.topLightSheenStrength * 0.72,
                        isDark: isDark,
                        backdropMode: spec.backdropMode,
                        crispness: spec.sheenSpecularCrispness
                    )

                    PurahMaterialGrainOverlay(
                        texture: spec.texture,
                        themeId: tokens.themeId,
                        isDark: isDark,
                        intensityScale: 0.55
                    )
                }
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .elevatedCard,
                placement: .underlay,
                cornerRadius: radius,
                accentColor: accent,
                surfaceFillHex: tokens.variant.cardFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
        }
    }

    @ViewBuilder
    private func cardRimOverlay(
        for tokens: PurahSurfaceTokens,
        shape: RoundedRectangle,
        radius: CGFloat,
        accent: Color
    ) -> some View {
        let spec = tokens.surfaceSpec
        let replacesAll = PurahSurfaceChromePolicy.replacesAllChrome(tokens: tokens, slot: .elevatedCard)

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
                        accent: accent
                    )
                }

                PurahStrokeStackOverlay(
                    shape: shape,
                    strokes: spec.cardStrokes,
                    slot: .elevatedCard,
                    tokens: tokens,
                    accent: accent
                )
            }

            PurahSurfaceCustomChromeLayer(
                tokens: tokens,
                slot: .elevatedCard,
                placement: .overlay,
                cornerRadius: radius,
                accentColor: accent,
                surfaceFillHex: tokens.variant.cardFillHex,
                glowStrengthOverride: reduceTransparency ? 0.0 : nil
            )
            .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}

public extension View {
    func liquidDrawerBackground(
        shape: UnevenRoundedRectangle,
        accentColor: Color,
        includesOuterShadow: Bool = true,
        edge: ScreenEdge? = nil
    ) -> some View {
        modifier(LiquidDrawerBackgroundModifier(
            shape: shape,
            accentColor: accentColor,
            includesOuterShadow: includesOuterShadow,
            edge: edge
        ))
    }

    func liquidCardBackground(cornerRadius: CGFloat? = nil, strokeColor: Color? = nil) -> some View {
        modifier(LiquidCardBackgroundModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
