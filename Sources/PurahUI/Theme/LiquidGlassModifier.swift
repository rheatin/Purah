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

// MARK: - Guaranteed Active Behind-Window Blur Backdrop (macOS 26+ Glass Companion)
private final class PassThroughVisualEffectView: NSVisualEffectView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct PurahActiveBlurBackdropView: NSViewRepresentable {
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> PassThroughVisualEffectView {
        let view = PassThroughVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = .hudWindow
        view.isEmphasized = false
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        return view
    }

    func updateNSView(_ view: PassThroughVisualEffectView, context: Context) {
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = .hudWindow
        view.isEmphasized = false
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if view.appearance?.name != targetAppearance?.name {
            view.appearance = targetAppearance
        }
    }
}

// MARK: - Apple Music Live Lyrics Aurora Background Modifier for Drawers
public struct LiquidDrawerBackgroundModifier: ViewModifier {
    public let shape: UnevenRoundedRectangle
    public let accentColor: Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(shape: UnevenRoundedRectangle, accentColor: Color) {
        self.shape = shape
        self.accentColor = accentColor
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let isDark = tokens.isDark
        let isLiquidGlass = tokens.materialPreset == .liquidGlass

        #if compiler(>=6.2)
        if isLiquidGlass && !reduceTransparency, #available(macOS 26.0, *) {
            let secondary = accentColor.harmonicSecondary()
            content
                .background {
                    ZStack {
                        // Layer 1: Guaranteed frame-#1 behind-window blur. AppKit `.active`
                        // never drops its blur pass on non-activating panels, cold-start
                        // mounts, rail relocations, or Dark <-> Light appearance flips.
                        PurahActiveBlurBackdropView(colorScheme: colorScheme)
                            .clipShape(shape)
                            .allowsHitTesting(false)

                        // Layer 2: Native macOS 26+ Apple Liquid Glass sheen & rim as an
                        // independent sibling (never nesting material inside `.glassEffect`).
                        Color.clear
                            .glassEffect(
                                .clear.tint(isDark ? Color.black.opacity(0.08) : Color.white.opacity(0.12)),
                                in: shape
                            )
                            .glassEffectTransition(.identity)

                        // Layer 3: Subtle clarity scrim + harmonic aurora clipped independently
                        // so no parent mask layer interferes with `.glassEffect`'s native rim.
                        ZStack {
                            Rectangle()
                                .fill(isDark ? Color.black.opacity(0.06) : Color.white.opacity(0.14))
                            LinearGradient(
                                stops: [
                                    .init(color: accentColor.opacity(isDark ? 0.11 : 0.05), location: 0.0),
                                    .init(color: secondary.opacity(isDark ? 0.06 : 0.025), location: 0.65),
                                    .init(color: Color.clear, location: 1.0)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                        .clipShape(shape)
                    }
                }
                .contentShape(shape)
                .shadow(
                    color: Color.black.opacity(isDark ? 0.28 : 0.08),
                    radius: isDark ? 16 : 18,
                    x: 0,
                    y: isDark ? 5 : 6
                )
        } else {
            fallbackDrawerBody(content: content, tokens: tokens, isDark: isDark, isLiquidGlass: isLiquidGlass)
        }
        #else
        fallbackDrawerBody(content: content, tokens: tokens, isDark: isDark, isLiquidGlass: isLiquidGlass)
        #endif
    }

    @ViewBuilder
    private func fallbackDrawerBody(
        content: Content,
        tokens: PurahSurfaceTokens,
        isDark: Bool,
        isLiquidGlass: Bool
    ) -> some View {
        content
            .background(
                auroraBackground(tokens: tokens)
            )
            .clipShape(shape)
            .contentShape(shape)
            .overlay(
                rimOverlay(for: tokens)
            )
            .shadow(
                color: isLiquidGlass ? Color.black.opacity(isDark ? 0.35 : 0.09) : tokens.ambientShadow,
                radius: isLiquidGlass ? (isDark ? 16 : 18) : tokens.variant.shadowRadius,
                x: 0,
                y: isDark ? 5 : 6
            )
            .shadow(
                color: isLiquidGlass ? (isDark ? .clear : Color.black.opacity(0.05)) : tokens.contactShadow,
                radius: 3,
                x: 0,
                y: 1
            )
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
                switch tokens.materialPreset {
                case .liquidGlass:
                    if isDark {
                        Rectangle().fill(.ultraThinMaterial)
                    } else {
                        Rectangle().fill(.ultraThinMaterial)
                        Rectangle().fill(Color.white.opacity(0.32))
                    }
                case .frostedTonal:
                    Rectangle().fill(.regularMaterial)
                    Rectangle().fill(Color(hex: variant.drawerFillHex).opacity(0.92))
                case .mattePaper:
                    Rectangle().fill(Color(hex: variant.drawerFillHex).opacity(0.98))
                case .slateNeon:
                    Rectangle().fill(.ultraThinMaterial)
                    Rectangle().fill(Color(hex: variant.drawerFillHex).opacity(variant.drawerFillOpacity))
                }
                if tokens.materialPreset == .liquidGlass || variant.auroraEnabled {
                    LinearGradient(
                        stops: [
                            .init(color: accentColor.opacity(isDark ? 0.14 : 0.065), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.09 : 0.032), location: 0.65),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(tokens.materialPreset == .liquidGlass ? 1.0 : (variant.auroraStrength / 0.42))
                }
            }
        }
    }

    @ViewBuilder
    private func rimOverlay(for tokens: PurahSurfaceTokens) -> some View {
        let width = tokens.geometry.borderWidth
        let isDark = tokens.isDark
        if reduceTransparency {
            ZStack {
                shape.strokeBorder(
                    tokens.borderStyle == .runeAccent
                        ? tokens.primaryAccent.opacity(0.55)
                        : tokens.hairlineBorder,
                    lineWidth: width
                )
                if tokens.borderStyle == .runeAccent {
                    RuneCornerOverlay(accentColor: tokens.primaryAccent, showsGlow: false)
                        .clipShape(shape)
                }
            }
        } else if tokens.borderStyle == .refractiveDoubleRim {
            // Exact Liquid Native parity: delicate single white hairline in Dark mode;
            // crisp inner specular rim + graphite hairline in Light mode.
            ZStack {
                if !isDark {
                    shape
                        .strokeBorder(Color.white.opacity(0.78), lineWidth: 1.0)
                        .padding(0.75)
                }
                shape.strokeBorder(
                    isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.11),
                    lineWidth: 0.8
                )
            }
        } else {
            ZStack {
                if tokens.borderStyle == .razorHairline {
                    shape.strokeBorder(tokens.hairlineBorder, lineWidth: width)
                }
                if tokens.borderStyle == .bevelTactile {
                    shape
                        .strokeBorder(Color.white.opacity(isDark ? 0.10 : 0.70), lineWidth: 1)
                        .padding(0.5)
                }
                shape.strokeBorder(
                    tokens.borderStyle == .runeAccent
                        ? tokens.primaryAccent.opacity(0.45)
                        : tokens.hairlineBorder,
                    lineWidth: width
                )
                if tokens.borderStyle == .runeAccent {
                    RuneCornerOverlay(accentColor: tokens.primaryAccent, showsGlow: true)
                        .clipShape(shape)
                }
            }
        }
    }
}

private struct RuneCornerOverlay: View {
    let accentColor: Color
    let showsGlow: Bool

    var body: some View {
        Canvas { context, size in
            let length: CGFloat = 8
            let inset: CGFloat = 6
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

            var paths: [Path] {
                var result: [Path] = []
                var path = Path()
                path.move(to: CGPoint(x: left, y: top + length))
                path.addLine(to: CGPoint(x: left, y: top))
                path.addLine(to: CGPoint(x: left + length, y: top))
                result.append(path)

                path = Path()
                path.move(to: CGPoint(x: right - length, y: top))
                path.addLine(to: CGPoint(x: right, y: top))
                path.addLine(to: CGPoint(x: right, y: top + length))
                result.append(path)

                path = Path()
                path.move(to: CGPoint(x: right, y: bottom - length))
                path.addLine(to: CGPoint(x: right, y: bottom))
                path.addLine(to: CGPoint(x: right - length, y: bottom))
                result.append(path)

                path = Path()
                path.move(to: CGPoint(x: left + length, y: bottom))
                path.addLine(to: CGPoint(x: left, y: bottom))
                path.addLine(to: CGPoint(x: left, y: bottom - length))
                result.append(path)
                return result
            }

            for path in paths {
                context.stroke(
                    path,
                    with: .color(accentColor.opacity(0.82)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .allowsHitTesting(false)
        .shadow(color: showsGlow ? accentColor.opacity(0.30) : .clear, radius: showsGlow ? 2.5 : 0)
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
        let isDark = tokens.isDark
        let isLiquidGlass = tokens.materialPreset == .liquidGlass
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
            .shadow(
                color: isLiquidGlass ? (isDark ? .clear : Color.black.opacity(0.035)) : tokens.contactShadow,
                radius: 2,
                x: 0,
                y: 1
            )
    }

    @ViewBuilder
    private func auroraCardBackground(accent: Color, tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let secondary = accent.harmonicSecondary()
        let isLiquidGlass = tokens.materialPreset == .liquidGlass

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface1)
            } else if isLiquidGlass {
                // Airy translucent tint lets the drawer's native Liquid Glass refraction
                // shine cleanly through inner rows without nesting a second glass buffer.
                if isDark {
                    Color.white.opacity(0.055)
                } else {
                    Color.white.opacity(0.38)
                }
                LinearGradient(
                    stops: [
                        .init(color: accent.opacity(isDark ? 0.10 : 0.04), location: 0.0),
                        .init(color: secondary.opacity(isDark ? 0.06 : 0.02), location: 0.70),
                        .init(color: Color.clear, location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            } else {
                Rectangle().fill(tokens.cardFill)
                if tokens.auroraEnabled {
                    LinearGradient(
                        stops: [
                            .init(color: accent.opacity(isDark ? 0.12 : 0.045), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.08 : 0.025), location: 0.70),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(tokens.auroraStrength / 0.42)
                }
            }
        }
    }

    @ViewBuilder
    private func cardRimOverlay(for tokens: PurahSurfaceTokens, shape: RoundedRectangle) -> some View {
        if reduceTransparency {
            shape.strokeBorder(
                tokens.borderStyle == .runeAccent
                    ? tokens.primaryAccent.opacity(0.45)
                    : tokens.hairlineBorder,
                lineWidth: tokens.geometry.borderWidth
            )
        } else if tokens.materialPreset == .liquidGlass {
            shape.strokeBorder(
                tokens.isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.085),
                lineWidth: 0.8
            )
        } else {
            ZStack {
                if tokens.borderStyle == .razorHairline {
                    shape.strokeBorder(tokens.hairlineBorder, lineWidth: 1)
                } else if tokens.borderStyle == .bevelTactile {
                    shape
                        .strokeBorder(
                            Color.white.opacity(tokens.isDark ? 0.08 : 0.68),
                            lineWidth: 1
                        )
                        .padding(0.5)
                    shape
                        .strokeBorder(
                            Color.black.opacity(tokens.isDark ? 0.14 : 0.06),
                            lineWidth: 1
                        )
                        .padding(-0.5)
                }

                shape.strokeBorder(
                    tokens.borderStyle == .runeAccent
                        ? tokens.primaryAccent.opacity(0.35)
                        : tokens.cardBorder,
                    lineWidth: tokens.geometry.borderWidth
                )
            }
        }
    }
}

public extension View {
    func liquidDrawerBackground(shape: UnevenRoundedRectangle, accentColor: Color) -> some View {
        modifier(LiquidDrawerBackgroundModifier(shape: shape, accentColor: accentColor))
    }

    func liquidCardBackground(cornerRadius: CGFloat? = nil, strokeColor: Color? = nil) -> some View {
        modifier(LiquidCardBackgroundModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
