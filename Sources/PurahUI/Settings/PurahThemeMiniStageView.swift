// Sources/PurahUI/Settings/PurahThemeMiniStageView.swift
import SwiftUI
import PurahCore

/// Miniature (~58pt) live tactile preview stage for a `PurahThemePack`.
///
/// Renders the pack's real material grain, top ambient light sheen, edge/rim
/// treatment, a `-Z` sunken search well on the left, and a `+Z` raised tactile
/// keycap pill on the right. When `pack.id == ThemeManager.shared.activeThemePack.id`,
/// reads `ThemeManager.shared.activeThemePack` directly so live tactility slider
/// overrides reflect in real time.
public struct PurahThemeMiniStageView: View {
    public let pack: PurahThemePack

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(pack: PurahThemePack) {
        self.pack = pack
    }

    private var effectivePack: PurahThemePack {
        let manager = ThemeManager.shared
        let active = manager.activeThemePack
        if pack.id == active.id {
            return active
        }
        if manager.rawThemePack(for: pack.id) != nil {
            return manager.resolvedThemePack(for: pack.id)
        }
        return pack
    }

    public var body: some View {
        let resolvedPack = effectivePack
        let tokens = PurahSurfaceTokens(themePack: resolvedPack, colorScheme: colorScheme)
        let isDark = tokens.isDark
        let stageRadius = CGFloat(min(max(tokens.geometry.drawerOuterRadius, 5), 12))
        let stageShape = RoundedRectangle(cornerRadius: stageRadius, style: .continuous)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        HStack(spacing: 8) {
            // Left: -Z sunken search well
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(accentInk)

                VStack(alignment: .leading, spacing: 2.5) {
                    Capsule()
                        .fill(tokens.hudPrimaryInk.opacity(isDark ? 0.52 : 0.45))
                        .frame(width: 34, height: 2.5)
                    Capsule()
                        .fill(tokens.hudSecondaryInk.opacity(isDark ? 0.42 : 0.36))
                        .frame(width: 22, height: 2.0)
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .purahRecessedWell(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                isFocused: false,
                accentColor: tokens.primaryAccent,
                themePack: resolvedPack
            )

            // Right: +Z raised tactile keycap pill
            miniKeycapPill(tokens: tokens)
        }
        .padding(8)
        .frame(height: 58)
        .frame(maxWidth: .infinity)
        .background(stageBackdrop(tokens: tokens))
        .clipShape(stageShape)
        .overlay(stageRimOverlay(tokens: tokens, shape: stageShape))
        .background {
            if tokens.isNeumorphic && !reduceTransparency {
                PurahNeumorphicSeatedShadowBackground(
                    shape: stageShape,
                    baseFill: Color(hex: tokens.variant.drawerFillHex),
                    isDark: isDark,
                    lightColor: tokens.neumorphicLightShadowColor,
                    darkColor: tokens.neumorphicDarkShadowColor,
                    isHovered: false,
                    isPressed: false
                )
            }
        }
        .shadow(
            color: tokens.isNeumorphic
                ? .clear
                : tokens.elevatedBottomContactShadow.opacity(0.65),
            radius: tokens.isNeumorphic ? 0 : 2,
            x: 0,
            y: tokens.isNeumorphic ? 0 : 1
        )
    }

    @ViewBuilder
    private func miniKeycapPill(tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let radius = CGFloat(tokens.geometry.controlRadius)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        HStack(spacing: 5) {
            Circle()
                .fill(tokens.primaryAccent)
                .frame(width: 6, height: 6)
                .shadow(
                    color: tokens.glowEnabled ? tokens.primaryAccent.opacity(0.55) : .clear,
                    radius: tokens.glowEnabled ? 2.5 : 0
                )

            Capsule()
                .fill(tokens.hudPrimaryInk.opacity(isDark ? 0.72 : 0.65))
                .frame(width: 20, height: 3)

            Capsule()
                .fill(accentInk.opacity(0.80))
                .frame(width: 3, height: 10)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxHeight: .infinity)
        .background(
            ZStack {
                if tokens.isNeumorphic {
                    PurahNeumorphicSeatedShadowBackground(
                        shape: shape,
                        baseFill: tokens.controlElevatedFill,
                        isDark: isDark,
                        lightColor: tokens.neumorphicLightShadowColor,
                        darkColor: tokens.neumorphicDarkShadowColor,
                        isHovered: false,
                        isPressed: false
                    )
                } else {
                    shape.fill(tokens.controlElevatedFill)
                }
                PurahTopLightSheenOverlay(
                    strength: tokens.topLightSheenStrength * 0.68,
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
                } else {
                    if tokens.elevatedSpecularStrength > 0.05 {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        tokens.elevatedTopCatchlight,
                                        tokens.elevatedTopCatchlight.opacity(0.16),
                                        Color.clear
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.95
                            )
                            .padding(0.4)
                    }
                    PurahBottomContactBevelOverlay(
                        shape: shape,
                        shadowColor: tokens.elevatedBottomContactShadow.opacity(isDark ? 0.85 : 0.65),
                        lineWidth: 0.9
                    )
                    .padding(0.3)
                    shape.strokeBorder(
                        tokens.cardBorder,
                        lineWidth: min(1.0, max(0.75, tokens.geometry.borderWidth))
                    )
                }
            }
            .allowsHitTesting(false)
        )
        .shadow(
            color: tokens.isNeumorphic
                ? .clear
                : tokens.elevatedBottomContactShadow,
            radius: tokens.isNeumorphic ? 0 : 1.8,
            x: 0,
            y: tokens.isNeumorphic ? 0 : 1.1
        )
    }

    @ViewBuilder
    private func stageBackdrop(tokens: PurahSurfaceTokens) -> some View {
        let isDark = tokens.isDark
        let variant = tokens.variant
        let secondary = tokens.primaryAccent.harmonicSecondary()

        ZStack {
            if reduceTransparency {
                Rectangle().fill(tokens.surface0)
            } else {
                switch tokens.backdropMode {
                case .hudGlass:
                    // Simulate frosted glass refraction cleanly inside opaque settings cards
                    LinearGradient(
                        colors: isDark
                            ? [Color(hex: "#192438"), Color(hex: "#121A2B")]
                            : [Color(hex: "#DCE9F8"), Color(hex: "#EDF2F8")],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .allowsHitTesting(false)
                    let hudTintOpacity = isDark
                        ? min(max(0.24 + (variant.drawerFillOpacity - 0.40) * 0.80, 0.20), 0.72)
                        : min(max(0.32 + (variant.drawerFillOpacity - 0.40) * 0.85, 0.26), 0.82)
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
                            .init(color: tokens.primaryAccent.opacity(isDark ? 0.16 : 0.08), location: 0.0),
                            .init(color: secondary.opacity(isDark ? 0.09 : 0.04), location: 0.65),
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
    private func stageRimOverlay(tokens: PurahSurfaceTokens, shape: RoundedRectangle) -> some View {
        let width = tokens.geometry.borderWidth
        let isDark = tokens.isDark
        let topSpecular = tokens.elevatedTopCatchlight

        if reduceTransparency {
            ZStack {
                shape.strokeBorder(tokens.hairlineBorder, lineWidth: width)
                if tokens.borderStyle == .runeAccent {
                    MiniRuneCornerOverlay(
                        specularColor: Color(hex: tokens.variant.specularBorderHex)
                            .opacity(tokens.variant.specularBorderOpacity),
                        accentColor: tokens.primaryAccent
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
            PurahNeumorphicInnerPillowOverlay(
                shape: shape,
                isDark: isDark,
                lightColor: tokens.neumorphicLightShadowColor,
                darkColor: tokens.neumorphicDarkShadowColor,
                isPressed: false
            )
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
                                        .init(color: topSpecular.opacity(0.22), location: 0.16),
                                        .init(color: Color.clear, location: 0.36)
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

                shape.strokeBorder(tokens.hairlineBorder, lineWidth: width)

                if tokens.borderStyle == .runeAccent {
                    MiniRuneCornerOverlay(
                        specularColor: Color(hex: tokens.variant.specularBorderHex)
                            .opacity(tokens.variant.specularBorderOpacity),
                        accentColor: tokens.primaryAccent
                    )
                    .clipShape(shape)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

private struct MiniRuneCornerOverlay: View {
    let specularColor: Color
    let accentColor: Color

    var body: some View {
        Canvas { context, size in
            let length: CGFloat = 6.5
            let inset: CGFloat = 3.5
            let chamfer: CGFloat = 2.0
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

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
                    with: .color(specularColor.opacity(0.90)),
                    style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                )
            }

            let nodeCenters = [
                CGPoint(x: left + chamfer + 1.2, y: top + chamfer + 1.2),
                CGPoint(x: right - chamfer - 1.2, y: top + chamfer + 1.2),
                CGPoint(x: right - chamfer - 1.2, y: bottom - chamfer - 1.2),
                CGPoint(x: left + chamfer + 1.2, y: bottom - chamfer - 1.2)
            ]
            for center in nodeCenters {
                let dotRect = CGRect(x: center.x - 1.0, y: center.y - 1.0, width: 2.0, height: 2.0)
                context.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(accentColor.opacity(0.95))
                )
            }
        }
        .allowsHitTesting(false)
    }
}
