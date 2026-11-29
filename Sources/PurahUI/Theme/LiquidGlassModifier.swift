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

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let isDark = tokens.isDark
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
                color: tokens.ambientShadow,
                radius: tokens.variant.shadowRadius,
                x: 0,
                y: isDark ? 5 : 6
            )
            .shadow(
                color: tokens.contactShadow,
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
                        Rectangle().fill(.regularMaterial)
                        Rectangle().fill(Color.white.opacity(0.54))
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
                if variant.auroraEnabled {
                    LinearGradient(
                        stops: [
                            .init(color: accentColor.opacity(isDark ? 0.14 : 0.065), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.09 : 0.032), location: 0.65),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .opacity(variant.auroraStrength / 0.42)
                }
            }
        }
    }

    @ViewBuilder
    private func rimOverlay(for tokens: PurahSurfaceTokens) -> some View {
        let width = tokens.geometry.borderWidth
        if reduceTransparency || tokens.borderStyle == .razorHairline {
            shape.strokeBorder(tokens.hairlineBorder, lineWidth: width)
        } else {
            ZStack {
                if tokens.borderStyle == .bevelTactile {
                    shape
                        .strokeBorder(Color.white.opacity(tokens.isDark ? 0.10 : 0.70), lineWidth: 1)
                        .padding(0.5)
                } else {
                    shape
                        .strokeBorder(tokens.innerSpecularBorder, lineWidth: 1)
                        .padding(0.75)
                }
                shape.strokeBorder(
                    tokens.borderStyle == .runeAccent
                        ? tokens.primaryAccent.opacity(0.45)
                        : tokens.hairlineBorder,
                    lineWidth: width
                )
            }
        }
    }
}

// MARK: - Apple Music Aurora Card Modifier
public struct LiquidCardBackgroundModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let strokeColor: Color?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(cornerRadius: CGFloat = 10, strokeColor: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.strokeColor = strokeColor
    }

    public func body(content: Content) -> some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let radius = cornerRadius == PurahItemRhythm.rowCornerRadius
            ? CGFloat(tokens.geometry.cardRadius)
            : cornerRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accent = strokeColor ?? Color.accentColor

        content
            .background(
                auroraCardBackground(accent: accent, tokens: tokens)
            )
            .clipShape(shape)
            .overlay(
                shape
                    .strokeBorder(
                        tokens.cardBorder,
                        lineWidth: tokens.geometry.borderWidth
                    )
            )
            .shadow(
                color: tokens.contactShadow,
                radius: 2,
                x: 0,
                y: 1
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
}

public extension View {
    func liquidDrawerBackground(shape: UnevenRoundedRectangle, accentColor: Color) -> some View {
        modifier(LiquidDrawerBackgroundModifier(shape: shape, accentColor: accentColor))
    }

    func liquidCardBackground(cornerRadius: CGFloat = 10, strokeColor: Color? = nil) -> some View {
        modifier(LiquidCardBackgroundModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
