// Sources/PurahUI/Theme/LiquidGlassModifier.swift
import SwiftUI
import AppKit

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
///
/// Why not SwiftUI `.glassEffect(.clear)` on borderless `.nonactivatingPanel` drawers:
/// - macOS 26/27's WindowServer `glassBackground` pass intermittently drops interior
///   blur on a drawer's first mount (rendering curved edge lensing over unblurred text).
/// - Stacking `.glassEffect` above an `NSVisualEffectView` creates two `windowServerAware`
///   `CABackdropLayer`s where the upper glass layer re-samples raw unblurred pixels and
///   overwrites the lower blur.
/// - Lowering `NSVisualEffectView.alphaValue < 1.0` leaks raw unblurred background text.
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

// MARK: - Apple Music Live Lyrics Aurora Background Modifier for Drawers
public struct LiquidDrawerBackgroundModifier: ViewModifier {
    public let shape: UnevenRoundedRectangle
    public let accentColor: Color
    public let includesOuterShadow: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(shape: UnevenRoundedRectangle, accentColor: Color, includesOuterShadow: Bool = true) {
        self.shape = shape
        self.accentColor = accentColor
        self.includesOuterShadow = includesOuterShadow
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let isDark = tokens.isDark
        let isWarmMatte = tokens.backdropMode == .opaqueMatte && !isDark
        let ambientColor = isWarmMatte
            ? Color(hex: "#524634").opacity(tokens.variant.shadowOpacity)
            : tokens.ambientShadow

        let card = content
            .background(
                auroraBackground(tokens: tokens)
            )
            .clipShape(shape)
            .contentShape(shape)
            .overlay(
                rimOverlay(for: tokens)
            )

        if includesOuterShadow {
            card
                .shadow(
                    color: ambientColor,
                    radius: tokens.variant.shadowRadius,
                    x: 0,
                    y: isDark ? 5 : 6
                )
                .shadow(
                    color: tokens.elevatedBottomContactShadow,
                    radius: 3,
                    x: 0,
                    y: 1
                )
        } else {
            card
        }
    }

    @ViewBuilder
    private func auroraBackground(tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let secondary = accentColor.harmonicSecondary()
        let variant = tokens.variant

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface0)
            } else {
                switch tokens.backdropMode {
                case .hudGlass:
                    PurahActiveBlurBackdropView(colorScheme: tokens.colorScheme)
                        .allowsHitTesting(false)
                    let hudTintOpacity = isDark
                        ? min(max(0.08 + (variant.drawerFillOpacity - 0.40) * 0.85, 0.06), 0.62)
                        : min(max(0.18 + (variant.drawerFillOpacity - 0.40) * 0.95, 0.12), 0.78)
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

                if variant.auroraEnabled {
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

                PurahTopLightSheenOverlay(
                    strength: tokens.topLightSheenStrength,
                    isDark: isDark,
                    backdropMode: tokens.backdropMode,
                    grainKind: tokens.grainKind
                )

                PurahMaterialGrainOverlay(
                    grainKind: tokens.grainKind,
                    intensity: tokens.grainIntensity,
                    scale: tokens.grainScale,
                    isDark: isDark
                )
            }
        }
    }

    @ViewBuilder
    private func rimOverlay(for tokens: PurahSurfaceTokens) -> some View {
        let width = tokens.geometry.borderWidth
        let isDark = tokens.isDark
        let topSpecular = tokens.elevatedTopCatchlight

        if reduceTransparency {
            ZStack {
                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: width
                )
                if tokens.borderStyle == .runeAccent {
                    RuneCornerOverlay(
                        frameColor: tokens.hairlineBorder,
                        specularColor: Color(hex: tokens.variant.specularBorderHex)
                            .opacity(tokens.variant.specularBorderOpacity),
                        accentColor: tokens.primaryAccent,
                        showsGlow: false
                    )
                    .clipShape(shape)
                }
            }
            .allowsHitTesting(false)
        } else if tokens.borderStyle == .refractiveDoubleRim {
            ZStack {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                topSpecular,
                                topSpecular.opacity(0.28),
                                topSpecular.opacity(0.08)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: isDark ? 0.9 : 1.05
                    )
                    .padding(0.75)

                shape.strokeBorder(tokens.hairlineBorder, lineWidth: width)
            }
            .allowsHitTesting(false)
        } else if tokens.isNeumorphic {
            ZStack {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            tokens.neumorphicLightShadowColor,
                            Color.clear,
                            tokens.neumorphicDarkShadowColor.opacity(0.85)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.65
                )
            }
            .allowsHitTesting(false)
        } else {
            ZStack {
                if tokens.borderStyle == .bevelTactile {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    topSpecular,
                                    topSpecular.opacity(isDark ? 0.14 : 0.35),
                                    Color.clear
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1.0
                        )
                        .padding(0.6)
                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(isDark ? 0.85 : 0.65),
                        lineWidth: 1.0
                    )
                } else if tokens.borderStyle == .razorHairline {
                    if tokens.elevatedSpecularStrength > 0.05 {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: [
                                        .init(color: topSpecular, location: 0.0),
                                        .init(color: topSpecular.opacity(0.22), location: 0.14),
                                        .init(color: Color.clear, location: 0.32)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.0
                            )
                            .padding(0.5)
                    }
                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(isDark ? 0.92 : 0.72),
                        lineWidth: 1.0
                    )
                    .padding(0.4)
                } else if tokens.borderStyle == .runeAccent {
                    if tokens.elevatedSpecularStrength > 0.05 {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: [
                                        .init(color: topSpecular, location: 0.0),
                                        .init(color: Color.clear, location: 0.35)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.5)
                    }
                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(isDark ? 0.85 : 0.62),
                        lineWidth: 1.0
                    )
                }

                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: width
                )

                if tokens.borderStyle == .runeAccent {
                    RuneCornerOverlay(
                        frameColor: tokens.hairlineBorder,
                        specularColor: Color(hex: tokens.variant.specularBorderHex)
                            .opacity(tokens.variant.specularBorderOpacity),
                        accentColor: tokens.primaryAccent,
                        showsGlow: tokens.glowEnabled && tokens.glowStrength > 0.05
                    )
                    .clipShape(shape)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct RuneCornerOverlay: View {
    let frameColor: Color
    let specularColor: Color
    let accentColor: Color
    let showsGlow: Bool

    var body: some View {
        Canvas { context, size in
            let length: CGFloat = 10
            let inset: CGFloat = 5.5
            let chamfer: CGFloat = 3
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

            // 1. Structural bronze-gold inner frame lines connecting corner brackets
            var frameTrace = Path()
            frameTrace.move(to: CGPoint(x: left + length + 4, y: top))
            frameTrace.addLine(to: CGPoint(x: right - length - 4, y: top))
            frameTrace.move(to: CGPoint(x: left + length + 4, y: bottom))
            frameTrace.addLine(to: CGPoint(x: right - length - 4, y: bottom))
            context.stroke(
                frameTrace,
                with: .color(frameColor.opacity(0.75)),
                style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
            )

            // 2. Corner Sheikah chamfered L-brackets in ancient bronze-gold
            var corners: [Path] = []
            var p = Path()
            p.move(to: CGPoint(x: left, y: top + length))
            p.addLine(to: CGPoint(x: left, y: top + chamfer))
            p.addLine(to: CGPoint(x: left + chamfer, y: top))
            p.addLine(to: CGPoint(x: left + length, y: top))
            corners.append(p)

            p = Path()
            p.move(to: CGPoint(x: right - length, y: top))
            p.addLine(to: CGPoint(x: right - chamfer, y: top))
            p.addLine(to: CGPoint(x: right, y: top + chamfer))
            p.addLine(to: CGPoint(x: right, y: top + length))
            corners.append(p)

            p = Path()
            p.move(to: CGPoint(x: right, y: bottom - length))
            p.addLine(to: CGPoint(x: right, y: bottom - chamfer))
            p.addLine(to: CGPoint(x: right - chamfer, y: bottom))
            p.addLine(to: CGPoint(x: right - length, y: bottom))
            corners.append(p)

            p = Path()
            p.move(to: CGPoint(x: left + length, y: bottom))
            p.addLine(to: CGPoint(x: left + chamfer, y: bottom))
            p.addLine(to: CGPoint(x: left, y: bottom - chamfer))
            p.addLine(to: CGPoint(x: left, y: bottom - length))
            corners.append(p)

            for path in corners {
                context.stroke(
                    path,
                    with: .color(specularColor.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
                )
            }

            // 3. Glowing Sheikah cyan corner node dots inside chamfered elbows
            let nodeCenters = [
                CGPoint(x: left + chamfer + 1.5, y: top + chamfer + 1.5),
                CGPoint(x: right - chamfer - 1.5, y: top + chamfer + 1.5),
                CGPoint(x: right - chamfer - 1.5, y: bottom - chamfer - 1.5),
                CGPoint(x: left + chamfer + 1.5, y: bottom - chamfer - 1.5)
            ]
            for center in nodeCenters {
                let dotRect = CGRect(x: center.x - 1.3, y: center.y - 1.3, width: 2.6, height: 2.6)
                context.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(accentColor.opacity(0.92))
                )
            }

            // 4. Crisp mid-edge rune telemetry ticks in Sheikah Cyan
            if size.width > 90 {
                let midX = size.width * 0.5
                var tick = Path()
                tick.move(to: CGPoint(x: midX - 6, y: top))
                tick.addLine(to: CGPoint(x: midX - 2, y: top + 2.5))
                tick.addLine(to: CGPoint(x: midX + 2, y: top + 2.5))
                tick.addLine(to: CGPoint(x: midX + 6, y: top))
                context.stroke(
                    tick,
                    with: .color(accentColor.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )
            }
            if size.height > 96 {
                let midY = size.height * 0.5
                var vTick = Path()
                vTick.move(to: CGPoint(x: right, y: midY - 5))
                vTick.addLine(to: CGPoint(x: right - 2.5, y: midY))
                vTick.addLine(to: CGPoint(x: right, y: midY + 5))
                context.stroke(
                    vTick,
                    with: .color(accentColor.opacity(0.80)),
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .allowsHitTesting(false)
        .shadow(color: showsGlow ? accentColor.opacity(0.32) : .clear, radius: showsGlow ? 2.5 : 0)
    }
}

// MARK: - Apple Music Aurora Card Modifier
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
                auroraCardBackground(accent: accent, tokens: tokens)
            )
            .clipShape(shape)
            .overlay(
                cardRimOverlay(for: tokens, shape: shape)
            )
            .background {
                if tokens.isNeumorphic && !reduceTransparency {
                    PurahNeumorphicSeatedShadowBackground(
                        shape: shape,
                        baseFill: tokens.cardFill,
                        isDark: tokens.isDark,
                        lightColor: tokens.neumorphicLightShadowColor,
                        darkColor: tokens.neumorphicDarkShadowColor,
                        isHovered: false,
                        isPressed: false
                    )
                }
            }
            .shadow(
                color: tokens.isNeumorphic ? .clear : tokens.elevatedBottomContactShadow,
                radius: tokens.isNeumorphic ? 0 : (tokens.backdropMode == .opaqueMatte && !tokens.isDark ? 3 : 2.5),
                x: 0,
                y: tokens.isNeumorphic ? 0 : 1.2
            )
    }

    @ViewBuilder
    private func auroraCardBackground(accent: Color, tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let secondary = accent.harmonicSecondary()

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface1)
            } else {
                Rectangle()
                    .fill(tokens.cardFill)
                    .allowsHitTesting(false)

                if tokens.auroraEnabled {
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

                PurahTopLightSheenOverlay(
                    strength: tokens.topLightSheenStrength * 0.72,
                    isDark: isDark,
                    backdropMode: tokens.backdropMode,
                    grainKind: tokens.grainKind
                )

                PurahMaterialGrainOverlay(
                    grainKind: tokens.grainKind,
                    intensity: tokens.grainIntensity * 0.55,
                    scale: tokens.grainScale,
                    isDark: isDark
                )
            }
        }
    }

    @ViewBuilder
    private func cardRimOverlay(for tokens: PurahSurfaceTokens, shape: RoundedRectangle) -> some View {
        let topSpecular = tokens.elevatedTopCatchlight
        let isDark = tokens.isDark

        Group {
            if reduceTransparency {
                shape.strokeBorder(
                    tokens.hairlineBorder,
                    lineWidth: tokens.geometry.borderWidth
                )
            } else if tokens.isNeumorphic {
                PurahNeumorphicInnerPillowOverlay(
                    shape: shape,
                    isDark: isDark,
                    lightColor: tokens.neumorphicLightShadowColor,
                    darkColor: tokens.neumorphicDarkShadowColor,
                    isPressed: false
                )
            } else if tokens.materialPreset == .liquidGlass {
                ZStack {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [topSpecular, topSpecular.opacity(0.18), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.9
                    )
                    .padding(0.5)
                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(isDark ? 0.72 : 0.48),
                        lineWidth: 0.85
                    )
                    shape.strokeBorder(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                }
            } else {
                ZStack {
                    if tokens.elevatedSpecularStrength > 0.05 {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    stops: tokens.borderStyle == .razorHairline
                                        ? [
                                            .init(color: topSpecular, location: 0.0),
                                            .init(color: topSpecular.opacity(0.22), location: 0.16),
                                            .init(color: Color.clear, location: 0.34)
                                        ]
                                        : [
                                            .init(color: topSpecular, location: 0.0),
                                            .init(color: topSpecular.opacity(isDark ? 0.12 : 0.30), location: 0.45),
                                            .init(color: Color.clear, location: 1.0)
                                        ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: tokens.borderStyle == .razorHairline ? 1.0 : 0.95
                            )
                            .padding(0.5)
                    }

                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(
                            tokens.borderStyle == .razorHairline
                                ? (isDark ? 0.92 : 0.72)
                                : (isDark ? 0.82 : 0.62)
                        ),
                        lineWidth: 1.0
                    )
                    .padding(tokens.borderStyle == .bevelTactile ? -0.35 : 0.4)

                    shape.strokeBorder(
                        tokens.borderStyle == .razorHairline || tokens.borderStyle == .runeAccent
                            ? tokens.hairlineBorder
                            : tokens.cardBorder,
                        lineWidth: tokens.geometry.borderWidth
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

public extension View {
    func liquidDrawerBackground(
        shape: UnevenRoundedRectangle,
        accentColor: Color,
        includesOuterShadow: Bool = true
    ) -> some View {
        modifier(LiquidDrawerBackgroundModifier(
            shape: shape,
            accentColor: accentColor,
            includesOuterShadow: includesOuterShadow
        ))
    }

    func liquidCardBackground(cornerRadius: CGFloat? = nil, strokeColor: Color? = nil) -> some View {
        modifier(LiquidCardBackgroundModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
