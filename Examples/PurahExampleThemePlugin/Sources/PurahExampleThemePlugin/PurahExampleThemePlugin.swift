// Examples/PurahExampleThemePlugin/Sources/PurahExampleThemePlugin/PurahExampleThemePlugin.swift
// Reference Track 2 Theme Package demonstrating PurahExternalThemeSDK (C-ABI v1).
import SwiftUI
import AppKit

/// A clean reference Track 2 theme renderer that paints a subtle aurora corner
/// sheen underlay on drawers/cards and crisp prism edge accents on overlays.
/// All hosted views are strictly click-through (`allowsHitTesting(false)`).
public struct AuroraPrismThemeRenderer: PurahExternalThemeRenderer {
    public nonisolated let id: String = "com.example.theme.aurora-prism"

    public nonisolated let underlaySlots: Set<PurahExternalSurfaceSlot> = [
        .drawerContainer,
        .elevatedCard
    ]

    public nonisolated let overlaySlots: Set<PurahExternalSurfaceSlot> = [
        .drawerContainer,
        .railBar
    ]

    public nonisolated var themePackJSON: String? {
        auroraPrismThemePackJSON
    }

    public nonisolated init() {}

    public func makeUnderlay(context: PurahExternalSurfaceContext) -> some View {
        let shape = context.drawerShape
        let primaryOpacity = context.isDark ? 0.14 : 0.10
        let secondaryOpacity = context.isDark ? 0.06 : 0.04

        ZStack {
            LinearGradient(
                colors: [
                    context.accentColor.opacity(primaryOpacity),
                    Color.clear,
                    context.accentColor.opacity(secondaryOpacity)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
        }
    }

    public func makeOverlay(context: PurahExternalSurfaceContext) -> some View {
        let shape = context.drawerShape
        let rimOpacity = context.isHovered ? 0.55 : (context.isDark ? 0.32 : 0.24)

        ZStack {
            switch context.slot {
            case .railBar:
                RoundedRectangle(cornerRadius: max(1, context.cornerRadius), style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(context.isDark ? 0.45 : 0.65),
                                context.accentColor.opacity(rimOpacity)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.75
                    )
            default:
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                context.accentColor.opacity(rimOpacity),
                                Color.clear,
                                Color.white.opacity(context.isDark ? 0.18 : 0.35)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: max(0.75, context.borderWidth)
                    )
            }
        }
    }
}

private let auroraPrismThemePackJSON = """
{
  "schemaVersion": 2,
  "id": "com.example.theme.aurora-prism",
  "name": "Aurora Prism",
  "author": "Purah Community",
  "version": "1.0.0",
  "summary": "Reference Track 2 Swift Theme Package with custom aurora prism underlay and rim overlays.",
  "materialPreset": "liquidGlass",
  "borderStyle": "refractiveDoubleRim",
  "typographyStyle": "rounded",
  "podAccentPolicy": "perPod",
  "geometry": {
    "drawerOuterRadius": 12,
    "steppedOuterRadius": 9,
    "drawerPadding": 10,
    "cardRadius": 8,
    "controlRadius": 6,
    "borderWidth": 0.9
  },
  "dark": {
    "surface0Hex": "#0E131D",
    "surface1Hex": "#141B29",
    "surface2Hex": "#1B2436",
    "surface3Hex": "#222E44",
    "surface4Hex": "#2A3852",
    "drawerFillHex": "#111724",
    "drawerFillOpacity": 0.80,
    "cardFillHex": "#182133",
    "cardFillOpacity": 0.86,
    "controlFillHex": "#202C42",
    "controlFillOpacity": 0.82,
    "controlElevatedFillHex": "#26344E",
    "controlElevatedFillOpacity": 0.88,
    "hairlineBorderHex": "#8BE9FD",
    "hairlineBorderOpacity": 0.22,
    "specularBorderHex": "#FFFFFF",
    "specularBorderOpacity": 0.30,
    "primaryInkHex": "#F1F5FB",
    "secondaryInkHex": "#9EB0C9",
    "primaryAccentHex": "#38BDF8",
    "warningAccentHex": "#FBBF24",
    "dangerAccentHex": "#F87171",
    "successAccentHex": "#34D399",
    "auroraEnabled": true,
    "auroraStrength": 0.48,
    "glowEnabled": true,
    "glowStrength": 0.32,
    "shadowOpacity": 0.45,
    "shadowRadius": 26,
    "podPalette": {}
  },
  "light": {
    "surface0Hex": "#F8FAFC",
    "surface1Hex": "#F1F5F9",
    "surface2Hex": "#E2E8F0",
    "surface3Hex": "#CBD5E1",
    "surface4Hex": "#94A3B8",
    "drawerFillHex": "#FFFFFF",
    "drawerFillOpacity": 0.82,
    "cardFillHex": "#F8FAFC",
    "cardFillOpacity": 0.90,
    "controlFillHex": "#EEF2F7",
    "controlFillOpacity": 0.86,
    "controlElevatedFillHex": "#FFFFFF",
    "controlElevatedFillOpacity": 0.92,
    "hairlineBorderHex": "#0F172A",
    "hairlineBorderOpacity": 0.12,
    "specularBorderHex": "#FFFFFF",
    "specularBorderOpacity": 0.78,
    "primaryInkHex": "#0F172A",
    "secondaryInkHex": "#475569",
    "primaryAccentHex": "#0284C7",
    "warningAccentHex": "#D97706",
    "dangerAccentHex": "#DC2626",
    "successAccentHex": "#059669",
    "auroraEnabled": true,
    "auroraStrength": 0.25,
    "glowEnabled": false,
    "glowStrength": 0.14,
    "shadowOpacity": 0.18,
    "shadowRadius": 22,
    "podPalette": {}
  }
}
"""

// MARK: - C-ABI v1 Entry Points

private let sharedRenderer = AuroraPrismThemeRenderer()

@_cdecl("purahThemeABIVersion")
public func purahThemeABIVersion() -> UnsafePointer<CChar> {
    PurahExternalThemeBridge.abiVersion()
}

@_cdecl("purahThemeRendererId")
public func purahThemeRendererId() -> UnsafePointer<CChar> {
    PurahExternalThemeBridge.rendererId(sharedRenderer)
}

@_cdecl("purahThemePackJSON")
public func purahThemePackJSON() -> UnsafePointer<CChar>? {
    PurahExternalThemeBridge.themePackJSON(sharedRenderer)
}

@_cdecl("purahThemeSupportedUnderlaySlotsMask")
public func purahThemeSupportedUnderlaySlotsMask() -> UInt32 {
    PurahExternalThemeBridge.underlayMask(sharedRenderer)
}

@_cdecl("purahThemeSupportedOverlaySlotsMask")
public func purahThemeSupportedOverlaySlotsMask() -> UInt32 {
    PurahExternalThemeBridge.overlayMask(sharedRenderer)
}

@_cdecl("purahThemeCreateSurfaceUnderlayView")
@MainActor
public func purahThemeCreateSurfaceUnderlayView(
    _ contextJSON: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    PurahExternalThemeBridge.createUnderlayView(sharedRenderer, json: contextJSON)
}

@_cdecl("purahThemeCreateSurfaceOverlayView")
@MainActor
public func purahThemeCreateSurfaceOverlayView(
    _ contextJSON: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    PurahExternalThemeBridge.createOverlayView(sharedRenderer, json: contextJSON)
}

@_cdecl("purahThemeUpdateSurfaceView")
@MainActor
public func purahThemeUpdateSurfaceView(
    _ viewPtr: UnsafeMutableRawPointer,
    _ contextJSON: UnsafePointer<CChar>
) {
    PurahExternalThemeBridge.updateView(viewPtr, json: contextJSON)
}
