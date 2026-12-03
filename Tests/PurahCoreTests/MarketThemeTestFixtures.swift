// Tests/PurahCoreTests/MarketThemeTestFixtures.swift
// Test-only fixture for the official example theme hosted on Purah-Market
// (https://github.com/rheatin/Purah-Market) so visual & physics regressions remain covered.
import Foundation
@testable import PurahCore

extension BuiltInThemePacks {
    public static let obsidianMono = PurahThemePack(
        schemaVersion: 2,
        id: "obsidian-mono",
        name: "Obsidian Mono",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Anodized CNC metal monochrome with milled tactile wells.",
        materialPreset: .frostedTonal,
        borderStyle: .razorHairline,
        typographyStyle: .sans,
        podAccentPolicy: .monochrome,
        geometry: .init(drawerOuterRadius: 6, steppedOuterRadius: 5, drawerPadding: 10, cardRadius: 5, controlRadius: 4, borderWidth: 1.0),
        typography: .init(displayFontFamily: "Helvetica Neue", bodyFontFamily: nil, monoFontFamily: "SF Mono", cjkFontFamily: nil, titleTracking: -0.25, labelTracking: 1.0, uppercaseSectionLabels: true),
        physics: PurahThemeSurfacePhysics(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.72,
            grainKind: .anodizedMetal,
            grainIntensity: 0.62,
            grainScale: 1.0,
            elevatedSpecularStrength: 0.92,
            elevatedBottomShadowStrength: 0.82,
            recessedInnerShadowStrength: 0.90,
            railFinish: .machinedMetal
        ),
        surfaceSpec: PurahThemeSurfaceSpec(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.72,
            sheenSpecularCrispness: 0.86,
            recessedFillStyle: .darkenedCutout,
            hudPillElevated: false,
            texture: PurahSurfaceTextureSpec(
                generator: .anisotropicLinear,
                assetRelativePath: nil,
                intensity: 0.62,
                scale: 1.0,
                blendMode: .overlay
            ),
            drawerOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.32, radius: 16, x: 0, y: 5),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.42, radius: 3, x: 0, y: 1)
            ],
            drawerStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.92,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.55
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            cardOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.38, radius: 2.5, x: 0, y: 1.2)
            ],
            cardInnerShadows: [],
            cardStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.92,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.52
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            wellOuterShadows: [],
            wellInnerShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.48, radius: 3.5, x: 0, y: 1.8)
            ],
            wellStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.65
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.90,
                    secondaryOpacity: 0.90
                )
            ],
            buttonOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.38, radius: 1.6, x: 0, y: 1.0)
            ],
            buttonStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.92,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.85,
                    secondaryOpacity: 0.85
                )
            ],
            kinematics: PurahPressKinematicsSpec(
                hoverScale: 1.0,
                pressScale: 0.965,
                pressOffsetX: 0.0,
                pressOffsetY: 0.6,
                hoverBorderBoost: 0.30
            ),
            railBar: PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.28,
                trailingShadowOpacity: 0.24,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.26
            ),
            renderer: nil
        ),
        dark: PurahThemeVariant(
            surface0Hex: "#07080B", surface1Hex: "#0F1115", surface2Hex: "#181C23", surface3Hex: "#20252E", surface4Hex: "#29303B",
            drawerFillHex: "#101318", drawerFillOpacity: 0.98,
            cardFillHex: "#1A1F27", cardFillOpacity: 0.98,
            controlFillHex: "#1E242E", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#272E3A", controlElevatedFillOpacity: 0.98,
            hairlineBorderHex: "#DCE3EE", hairlineBorderOpacity: 0.16,
            specularBorderHex: "#F0F5FF", specularBorderOpacity: 0.48,
            primaryInkHex: "#F4F4F4", secondaryInkHex: "#A9ABAE", primaryAccentHex: "#D6D8DB",
            warningAccentHex: "#E0A53D", dangerAccentHex: "#F26460", successAccentHex: "#55B36E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.44, shadowRadius: 16, podPalette: [:],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#F4F4F4", caretHex: "#D6D8DB", selectionHex: "#FFFFFF22",
                ansi16Hex: ["#0B0C0F","#C75450","#5C9A61","#B5893E","#5C7CBA","#8A6AB8","#5F9EA0","#A9ABAE","#6A6E76","#D76F6B","#7DB881","#D3A559","#7D9BD3","#A98BC7","#79C0C3","#F4F4F4"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#F4F6F9", surface1Hex: "#E5E8EE", surface2Hex: "#DCE0E8", surface3Hex: "#C9CFD9", surface4Hex: "#BCC3CF",
            drawerFillHex: "#E3E7EE", drawerFillOpacity: 0.98,
            cardFillHex: "#F1F3F7", cardFillOpacity: 0.98,
            controlFillHex: "#EAECEF", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#FFFFFF", controlElevatedFillOpacity: 0.99,
            hairlineBorderHex: "#0F141C", hairlineBorderOpacity: 0.18,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.92,
            primaryInkHex: "#171717", secondaryInkHex: "#5D5F62", primaryAccentHex: "#2B2B2B",
            warningAccentHex: "#8F3F04", dangerAccentHex: "#991B1B", successAccentHex: "#166534",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.11, shadowRadius: 12, podPalette: [:],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#171717", caretHex: "#2B2B2B", selectionHex: "#17171718",
                ansi16Hex: ["#171717","#8C2F2C","#3D6D40","#865B26","#3E5C88","#5F4E86","#44696B","#5D5F62","#7C7E81","#A64441","#547F57","#9E6B31","#4F6B9C","#7C68A6","#5B8A8D","#171717"]
            )
        ),
        isBuiltIn: false
    )

    /// All 5 classic reference packs (4 built-in + 1 Purah-Market example) for visual matrix tests.
    static let allReferencePacksForTests: [PurahThemePack] = [
        liquidNative, obsidianMono, sheikahSlate, daylightPaper, tactileStudio
    ]
}
