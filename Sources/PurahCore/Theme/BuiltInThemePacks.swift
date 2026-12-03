import Foundation

public enum BuiltInThemePacks {
    public static let all: [PurahThemePack] = [
        liquidNative,
        sheikahSlate
    ]
    public static let builtInIDs: Set<String> = Set(all.map(\.id))

    public static let defaultDarkTerminal = PurahThemeTerminalPalette(
        foregroundHex: "#EEF3F7",
        caretHex: "#2F6FED",
        selectionHex: "#2F6FED55",
        ansi16Hex: [
            "#151A23", "#FF5D5D", "#39D98A", "#E8B84C", "#4D9FFF", "#B57EDC", "#39C5CF", "#A7B1BD",
            "#6D7885", "#FF7B7B", "#5BE0A3", "#F5C767", "#70B1FF", "#C896EF", "#5DD8E4", "#EEF3F7"
        ]
    )

    public static let defaultLightTerminal = PurahThemeTerminalPalette(
        foregroundHex: "#17212B",
        caretHex: "#17419C",
        selectionHex: "#2F6FED33",
        ansi16Hex: [
            "#17212B", "#B3261E", "#146C43", "#9A6700", "#17419C", "#8250DF", "#0D6E6E", "#556371",
            "#57606A", "#C13515", "#116329", "#7D5700", "#0969DA", "#6639BA", "#0A7B83", "#17212B"
        ]
    )

    public static let darkTerminalFallback = defaultDarkTerminal
    public static let lightTerminalFallback = defaultLightTerminal

    public static let liquidNative = PurahThemePack(
        schemaVersion: 2,
        id: "liquid-native",
        name: "Liquid Native",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Purah's polished frosted-glass foundation.",
        materialPreset: .liquidGlass,
        borderStyle: .refractiveDoubleRim,
        typographyStyle: .rounded,
        podAccentPolicy: .perPod,
        physics: .defaultPhysics(for: .liquidGlass),
        surfaceSpec: PurahThemeSurfaceSpec(
            backdropMode: .hudGlass,
            topLightSheenStrength: 0.42,
            sheenSpecularCrispness: 0.42,
            recessedFillStyle: .darkenedCutout,
            hudPillElevated: true,
            texture: .none,
            drawerOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.36, radius: 28, x: 0, y: 5),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.22, radius: 3, x: 0, y: 1)
            ],
            drawerStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.75,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.08
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 0.8,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            cardOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.20, radius: 2.5, x: 0, y: 1.2)
            ],
            cardInnerShadows: [],
            cardStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.9,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 0.85,
                    inset: 0.0,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.28
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 0.8,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.72
                )
            ],
            wellOuterShadows: [],
            wellInnerShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.24, radius: 3.0, x: 0, y: 1.5)
            ],
            wellStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.42
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 0.8,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.85,
                    secondaryOpacity: 0.85
                )
            ],
            buttonOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.20, radius: 1.6, x: 0, y: 1.0)
            ],
            buttonStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 0.8,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.72
                )
            ],
            kinematics: PurahPressKinematicsSpec(
                hoverScale: 1.0,
                pressScale: 0.965,
                pressOffsetX: 0.0,
                pressOffsetY: 0.6,
                hoverBorderBoost: 0.35
            ),
            railBar: PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.45,
                trailingShadowOpacity: 0.14,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.38
            ),
            renderer: nil
        ),
        dark: PurahThemeVariant(
            surface0Hex: "#131920", surface1Hex: "#1A222B", surface2Hex: "#222C36", surface3Hex: "#2A3541", surface4Hex: "#323E4C",
            drawerFillHex: "#151A23", drawerFillOpacity: 0.78,
            cardFillHex: "#1B222D", cardFillOpacity: 0.86,
            controlFillHex: "#222C36", controlFillOpacity: 0.82,
            controlElevatedFillHex: "#283241", controlElevatedFillOpacity: 0.88,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.16,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.28,
            primaryInkHex: "#EEF3F7", secondaryInkHex: "#A7B2BC", primaryAccentHex: "#5894FF",
            warningAccentHex: "#FF9F0A", dangerAccentHex: "#FF453A", successAccentHex: "#30D158",
            auroraEnabled: true, auroraStrength: 0.42, glowEnabled: false, glowStrength: 0.30,
            shadowOpacity: 0.48, shadowRadius: 30, podPalette: [:],
            terminal: defaultDarkTerminal
        ),
        light: PurahThemeVariant(
            surface0Hex: "#FFFFFF", surface1Hex: "#F5F6F8", surface2Hex: "#ECEEF1", surface3Hex: "#E3E6EA", surface4Hex: "#D9DDE3",
            drawerFillHex: "#FFFFFF", drawerFillOpacity: 0.76,
            cardFillHex: "#F5F6F8", cardFillOpacity: 0.88,
            controlFillHex: "#ECEEF1", controlFillOpacity: 0.84,
            controlElevatedFillHex: "#FFFFFF", controlElevatedFillOpacity: 0.90,
            hairlineBorderHex: "#17212B", hairlineBorderOpacity: 0.14,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.72,
            primaryInkHex: "#17212B", secondaryInkHex: "#556371", primaryAccentHex: "#17419C",
            warningAccentHex: "#A05A00", dangerAccentHex: "#B3261E", successAccentHex: "#146C43",
            auroraEnabled: true, auroraStrength: 0.24, glowEnabled: false, glowStrength: 0.12,
            shadowOpacity: 0.18, shadowRadius: 24, podPalette: [:],
            terminal: defaultLightTerminal
        ),
        isBuiltIn: true,
        usesSystemSemanticPalette: true
    )

    public static let sheikahSlate = PurahThemePack(
        schemaVersion: 2,
        id: "sheikah-slate",
        name: "Sheikah Slate",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Etched obsidian slate with glowing ancient rune conduits.",
        materialPreset: .slateNeon,
        borderStyle: .runeAccent,
        typographyStyle: .monospaced,
        podAccentPolicy: .perPod,
        geometry: .init(drawerOuterRadius: 12, steppedOuterRadius: 8, drawerPadding: 12, cardRadius: 7, controlRadius: 5, borderWidth: 1.2),
        typography: .init(displayFontFamily: "Menlo", bodyFontFamily: "Avenir Next", monoFontFamily: "Menlo", cjkFontFamily: nil, titleTracking: 0.7, labelTracking: 1.3, uppercaseSectionLabels: true),
        physics: PurahThemeSurfacePhysics(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.54,
            grainKind: .etchedSlate,
            grainIntensity: 0.68,
            grainScale: 1.0,
            elevatedSpecularStrength: 0.78,
            elevatedBottomShadowStrength: 0.78,
            recessedInnerShadowStrength: 0.88,
            railFinish: .etchedRunes
        ),
        surfaceSpec: PurahThemeSurfaceSpec(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.54,
            sheenSpecularCrispness: 0.58,
            recessedFillStyle: .darkenedCutout,
            hudPillElevated: false,
            texture: PurahSurfaceTextureSpec(
                generator: .cellularEtch,
                assetRelativePath: nil,
                intensity: 0.68,
                scale: 1.0,
                blendMode: .overlay
            ),
            drawerOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.42, radius: 32, x: 0, y: 5),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.36, radius: 3, x: 0, y: 1)
            ],
            drawerStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.9,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.78,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.46
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.2,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            cardOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.34, radius: 2.5, x: 0, y: 1.2)
            ],
            cardInnerShadows: [],
            cardStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.78,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.44
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.2,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            wellOuterShadows: [],
            wellInnerShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.46, radius: 3.5, x: 0, y: 1.6)
            ],
            wellStrokes: [
                PurahStrokePassSpec(
                    colorRole: .accent,
                    width: 0.95,
                    inset: 1.1,
                    gradientMode: .uniform,
                    primaryOpacity: 0.28,
                    secondaryOpacity: 0.28
                ),
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.58
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.2,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.90,
                    secondaryOpacity: 0.90
                )
            ],
            buttonOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.34, radius: 1.6, x: 0, y: 1.0)
            ],
            buttonStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.78,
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
                hoverBorderBoost: 0.42
            ),
            railBar: PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.16,
                trailingShadowOpacity: 0.16,
                centerCreaseOpacity: 0.44,
                tickInterval: 14,
                tickOpacity: 0.32,
                innerPillowHighlightOpacity: 0.12
            ),
            renderer: PurahThemeRendererBinding(
                rendererId: "purah.sheikah-runes",
                chromeModes: [
                    PurahThemeSurfaceSlot.drawerContainer.rawValue: .augment,
                    PurahThemeSurfaceSlot.recessedWell.rawValue: .augment,
                    PurahThemeSurfaceSlot.railBar.rawValue: .augment
                ],
                params: [:]
            )
        ),
        dark: PurahThemeVariant(
            surface0Hex: "#07090E", surface1Hex: "#0D1118", surface2Hex: "#141A24", surface3Hex: "#1B2331", surface4Hex: "#232E40",
            drawerFillHex: "#0E1219", drawerFillOpacity: 0.98,
            cardFillHex: "#161D28", cardFillOpacity: 0.98,
            controlFillHex: "#1B2432", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#212D3E", controlElevatedFillOpacity: 0.98,
            hairlineBorderHex: "#D9A94E", hairlineBorderOpacity: 0.34,
            specularBorderHex: "#F5D284", specularBorderOpacity: 0.52,
            primaryInkHex: "#EDF4F2", secondaryInkHex: "#8BA2A8", primaryAccentHex: "#00F5D4",
            warningAccentHex: "#E5B95C", dangerAccentHex: "#F06458", successAccentHex: "#00C2A8",
            auroraEnabled: true, auroraStrength: 0.24, glowEnabled: true, glowStrength: 0.48,
            shadowOpacity: 0.52, shadowRadius: 32,
            podPalette: [
                "ai": "#00F5D4", "calendar": "#5EB0F2", "clipboard": "#31D9A4", "shelf": "#00C2A8",
                "vitals": "#FF9F0A", "music": "#A479E9", "notes": "#7FA3A8", "scripts": "#FFC65C",
                "terminal": "#51E6DB", "todo": "#5EB0F2"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#EDF4F2", caretHex: "#00F5D4", selectionHex: "#00F5D444",
                ansi16Hex: ["#07090E","#F96A5B","#31D9A4","#E5B95C","#5EB0F2","#A479E9","#21D9CF","#9DB1B8","#667F8D","#FF8C7D","#58E5B6","#FFD880","#85C5FF","#BB93F2","#51E6DB","#EDF4F2"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#F4F1EA", surface1Hex: "#EAE6DC", surface2Hex: "#E1DDD1", surface3Hex: "#CFC9BA", surface4Hex: "#C2BBAE",
            drawerFillHex: "#EAE6DC", drawerFillOpacity: 0.98,
            cardFillHex: "#F4F1E8", cardFillOpacity: 0.98,
            controlFillHex: "#E4DFD3", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#FAF8F2", controlElevatedFillOpacity: 0.99,
            hairlineBorderHex: "#8C6624", hairlineBorderOpacity: 0.30,
            specularBorderHex: "#FFF6DE", specularBorderOpacity: 0.78,
            primaryInkHex: "#142229", secondaryInkHex: "#52666E", primaryAccentHex: "#006359",
            warningAccentHex: "#7D520A", dangerAccentHex: "#A02A22", successAccentHex: "#005E52",
            auroraEnabled: true, auroraStrength: 0.14, glowEnabled: true, glowStrength: 0.20,
            shadowOpacity: 0.20, shadowRadius: 26,
            podPalette: [
                "ai": "#007A6E", "calendar": "#245D8F", "clipboard": "#0F5B5C", "shelf": "#267550",
                "vitals": "#9E6B14", "music": "#4B2F79", "notes": "#52666E", "scripts": "#7B4B09",
                "terminal": "#2C7071", "todo": "#1A4D7C"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#142229", caretHex: "#007A6E", selectionHex: "#00F5D444",
                ansi16Hex: ["#142229","#8F2520","#1B5E42","#7B4B09","#1A4D7C","#4B2F79","#0F5B5C","#52666E","#5A737D","#A93129","#267550","#8B5B10","#245D8F","#5D3E90","#2C7071","#142229"]
            )
        ),
        isBuiltIn: true
    )

    public static func builtIn(id: String) -> PurahThemePack? {
        all.first { $0.id == id }
    }
}
