import Foundation

public enum BuiltInThemePacks {
    public static let all: [PurahThemePack] = [
        liquidNative,
        obsidianMono,
        sheikahSlate,
        daylightPaper,
        tactileStudio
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
        isBuiltIn: true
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

    public static let daylightPaper = PurahThemePack(
        schemaVersion: 2,
        id: "daylight-paper",
        name: "Daylight Paper",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Warm cotton paper grain with letterpress controls and editorial serif type.",
        materialPreset: .mattePaper,
        borderStyle: .bevelTactile,
        typographyStyle: .serif,
        podAccentPolicy: .perPod,
        geometry: .init(drawerOuterRadius: 10, steppedOuterRadius: 7, drawerPadding: 12, cardRadius: 7, controlRadius: 5, borderWidth: 1.0),
        typography: .init(displayFontFamily: "New York", bodyFontFamily: "New York", monoFontFamily: "SF Mono", cjkFontFamily: "Songti SC", titleTracking: 0.15, labelTracking: 0.5, uppercaseSectionLabels: false),
        physics: PurahThemeSurfacePhysics(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.56,
            grainKind: .cottonPaper,
            grainIntensity: 0.65,
            grainScale: 1.0,
            elevatedSpecularStrength: 0.80,
            elevatedBottomShadowStrength: 0.62,
            recessedInnerShadowStrength: 0.72,
            railFinish: .paperBookmark
        ),
        surfaceSpec: PurahThemeSurfaceSpec(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.56,
            sheenSpecularCrispness: 0.35,
            recessedFillStyle: .darkenedCutout,
            hudPillElevated: false,
            texture: PurahSurfaceTextureSpec(
                generator: .organicFiber,
                assetRelativePath: nil,
                intensity: 0.65,
                scale: 1.0,
                blendMode: .multiply
            ),
            drawerOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.24, radius: 20, x: 0, y: 6),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.28, radius: 3, x: 0, y: 1)
            ],
            drawerStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.6,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.80,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.38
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
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.24, radius: 3.0, x: 0, y: 1.2)
            ],
            cardInnerShadows: [],
            cardStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.80,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: 1.0,
                    inset: -0.35,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.36
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.72
                )
            ],
            wellOuterShadows: [],
            wellInnerShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.34, radius: 3.0, x: 0, y: 1.5)
            ],
            wellStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: 0.56
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.88,
                    secondaryOpacity: 0.88
                )
            ],
            buttonOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.24, radius: 1.6, x: 0, y: 1.0)
            ],
            buttonStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: 0.80,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 1.0,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.75,
                    secondaryOpacity: 0.75
                )
            ],
            kinematics: PurahPressKinematicsSpec(
                hoverScale: 1.0,
                pressScale: 0.965,
                pressOffsetX: 0.0,
                pressOffsetY: 0.6,
                hoverBorderBoost: 0.28
            ),
            railBar: PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.42,
                trailingShadowOpacity: 0.18,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.08
            ),
            renderer: nil
        ),
        dark: PurahThemeVariant(
            surface0Hex: "#181614", surface1Hex: "#1F1C18", surface2Hex: "#23201D", surface3Hex: "#2B2723", surface4Hex: "#332E28",
            drawerFillHex: "#1B1916", drawerFillOpacity: 0.98,
            cardFillHex: "#23201D", cardFillOpacity: 0.96,
            controlFillHex: "#2B2723", controlFillOpacity: 0.94,
            controlElevatedFillHex: "#332E28", controlElevatedFillOpacity: 0.96,
            hairlineBorderHex: "#E8DCCE", hairlineBorderOpacity: 0.14,
            specularBorderHex: "#E8DCCE", specularBorderOpacity: 0.18,
            primaryInkHex: "#F2ECE3", secondaryInkHex: "#B3AA9E", primaryAccentHex: "#E87D52",
            warningAccentHex: "#D8A03D", dangerAccentHex: "#EE6B5D", successAccentHex: "#55B88A",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.42, shadowRadius: 24,
            podPalette: [
                "ai": "#A57BC8", "calendar": "#75A0D6", "clipboard": "#62B0A3", "shelf": "#66A878",
                "vitals": "#55B88A", "music": "#E87D52", "notes": "#D3A154", "scripts": "#D8A03D",
                "terminal": "#D8A03D", "todo": "#EE6B5D"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#F2ECE3", caretHex: "#E87D52", selectionHex: "#E87D5244",
                ansi16Hex: ["#181614","#E06A5B","#66A878","#D3A154","#75A0D6","#A57BC8","#62B0A3","#B3AA9E","#6E685F","#F08779","#7FBF90","#DDB268","#88B1E5","#BC8FDC","#76C4B8","#F2ECE3"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#F5F2EB", surface1Hex: "#FAF7F0", surface2Hex: "#EFE9DE", surface3Hex: "#E6DFD2", surface4Hex: "#DDD5C6",
            drawerFillHex: "#FAF7F0", drawerFillOpacity: 0.98,
            cardFillHex: "#F3EDE2", cardFillOpacity: 0.98,
            controlFillHex: "#EBE4D7", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#FFFDF8", controlElevatedFillOpacity: 0.99,
            hairlineBorderHex: "#48382B", hairlineBorderOpacity: 0.22,
            specularBorderHex: "#FFFDF8", specularBorderOpacity: 0.80,
            primaryInkHex: "#221D18", secondaryInkHex: "#635A4F", primaryAccentHex: "#A23B14",
            warningAccentHex: "#8A5B0A", dangerAccentHex: "#8C261C", successAccentHex: "#1F6B4E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.12, shadowRadius: 12,
            podPalette: [
                "ai": "#543D7B", "calendar": "#385C85", "clipboard": "#33605C", "shelf": "#3C6B45",
                "vitals": "#1F6B4E", "music": "#A23B14", "notes": "#6B4A0B", "scripts": "#8A5B0A",
                "terminal": "#8A5B0A", "todo": "#7C2C22"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#221D18", caretHex: "#A23B14", selectionHex: "#A23B1424",
                ansi16Hex: ["#221D18","#7C2C22","#3C6B45","#6B4A0B","#385C85","#543D7B","#33605C","#635A4F","#756B60","#99382C","#4B7F52","#7E5A12","#41688D","#624C8D","#437770","#221D18"]
            )
        ),
        isBuiltIn: true
    )

    public static let tactileStudio = PurahThemePack(
        schemaVersion: 2,
        id: "tactile-studio",
        name: "Tactile Studio",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Molded matte industrial elastomer with soft neumorphic relief and Braun accents.",
        materialPreset: .neumorphicSoft,
        borderStyle: .neumorphicExtruded,
        typographyStyle: .rounded,
        podAccentPolicy: .perPod,
        geometry: .init(drawerOuterRadius: 14, steppedOuterRadius: 10, drawerPadding: 12, cardRadius: 10, controlRadius: 8, borderWidth: 0.6),
        typography: .init(displayFontFamily: nil, bodyFontFamily: nil, monoFontFamily: "SF Mono", cjkFontFamily: nil, titleTracking: -0.1, labelTracking: 0.6, uppercaseSectionLabels: true),
        physics: .defaultPhysics(for: .neumorphicSoft),
        surfaceSpec: PurahThemeSurfaceSpec(
            backdropMode: .opaqueMatte,
            topLightSheenStrength: 0.50,
            sheenSpecularCrispness: 0.30,
            recessedFillStyle: .tintedSameSurface,
            hudPillElevated: false,
            texture: PurahSurfaceTextureSpec(
                generator: .uniformGaussian,
                assetRelativePath: nil,
                intensity: 0.36,
                scale: 1.0,
                blendMode: .softLight
            ),
            drawerOuterShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.34, radius: 22, x: 0, y: 5),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.28, radius: 3, x: 0, y: 1)
            ],
            drawerStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.65,
                    inset: 0.0,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: 0.82,
                    secondaryOpacity: 0.62
                )
            ],
            cardOuterShadows: [
                PurahShadowLayerSpec(colorRole: .specularLight, opacity: 0.48, radius: 1.5, x: -0.9, y: -0.9),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.46, radius: 1.8, x: 1.1, y: 1.4)
            ],
            cardInnerShadows: [
                PurahShadowLayerSpec(colorRole: .specularLight, opacity: 0.62, radius: 7.0, x: 1.0, y: 1.0),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.45, radius: 7.0, x: -1.0, y: -1.0)
            ],
            cardStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.6,
                    inset: 0.0,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.55
                )
            ],
            wellOuterShadows: [],
            wellInnerShadows: [
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.68, radius: 3.5, x: 1.5, y: 1.5),
                PurahShadowLayerSpec(colorRole: .specularLight, opacity: 0.66, radius: 3.0, x: -1.2, y: -1.2)
            ],
            wellStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.8,
                    inset: 0.4,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: 0.55,
                    secondaryOpacity: 0.72
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: 0.6,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.75,
                    secondaryOpacity: 0.75
                )
            ],
            buttonOuterShadows: [
                PurahShadowLayerSpec(colorRole: .specularLight, opacity: 0.48, radius: 1.5, x: -0.9, y: -0.9),
                PurahShadowLayerSpec(colorRole: .ambientDark, opacity: 0.46, radius: 1.8, x: 1.1, y: 1.4)
            ],
            buttonStrokes: [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.6,
                    inset: 0.0,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: 0.72,
                    secondaryOpacity: 0.55
                )
            ],
            kinematics: PurahPressKinematicsSpec(
                hoverScale: 1.0,
                pressScale: 0.965,
                pressOffsetX: 0.0,
                pressOffsetY: 0.6,
                hoverBorderBoost: 0.25
            ),
            railBar: PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.36,
                trailingShadowOpacity: 0.28,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.40
            ),
            renderer: nil
        ),
        dark: PurahThemeVariant(
            surface0Hex: "#181B20", surface1Hex: "#20242A", surface2Hex: "#272C34", surface3Hex: "#171A1F", surface4Hex: "#2D333C",
            drawerFillHex: "#20242A", drawerFillOpacity: 0.99,
            cardFillHex: "#272C34", cardFillOpacity: 1.0,
            controlFillHex: "#242930", controlFillOpacity: 1.0,
            controlElevatedFillHex: "#2D333C", controlElevatedFillOpacity: 1.0,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.08,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.16,
            primaryInkHex: "#ECEFF4", secondaryInkHex: "#949DA8", primaryAccentHex: "#FF6B35",
            warningAccentHex: "#F59E0B", dangerAccentHex: "#FF6B6B", successAccentHex: "#22C55E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.46, shadowRadius: 22,
            podPalette: [
                "ai": "#FF6B35", "calendar": "#60A5FA", "clipboard": "#2DD4BF", "shelf": "#818CF8",
                "vitals": "#4ADE80", "music": "#FB923C", "notes": "#FBBF24", "scripts": "#F59E0B",
                "terminal": "#94A3B8", "todo": "#FB7185"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#ECEFF4", caretHex: "#FF6B35", selectionHex: "#FF6B3544",
                ansi16Hex: ["#181B20","#EF4444","#4ADE80","#F59E0B","#60A5FA","#818CF8","#2DD4BF","#949DA8","#646E7A","#F87171","#6EE7B7","#FBBF24","#93C5FD","#A5B4FC","#5EEAD4","#ECEFF4"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#EEF1F6", surface1Hex: "#E3E7EE", surface2Hex: "#EBEEF4", surface3Hex: "#D3D8E2", surface4Hex: "#F2F5FA",
            drawerFillHex: "#E3E7EE", drawerFillOpacity: 0.99,
            cardFillHex: "#EBEEF4", cardFillOpacity: 1.0,
            controlFillHex: "#E4E8EE", controlFillOpacity: 1.0,
            controlElevatedFillHex: "#F2F5FA", controlElevatedFillOpacity: 1.0,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.65,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.92,
            primaryInkHex: "#1E232B", secondaryInkHex: "#5C6470", primaryAccentHex: "#B83500",
            warningAccentHex: "#8C4800", dangerAccentHex: "#B01C1C", successAccentHex: "#116932",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.16, shadowRadius: 16,
            podPalette: [
                "ai": "#FF581A", "calendar": "#2563EB", "clipboard": "#0D9488", "shelf": "#4F46E5",
                "vitals": "#16A34A", "music": "#EA580C", "notes": "#CA8A04", "scripts": "#D97706",
                "terminal": "#334155", "todo": "#E11D48"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#1E232B", caretHex: "#FF581A", selectionHex: "#FF581A28",
                ansi16Hex: ["#1E232B","#DC2626","#15803D","#D97706","#2563EB","#4F46E5","#0D9488","#5C6470","#707884","#EF4444","#16A34A","#F59E0B","#3B82F6","#6366F1","#14B8A6","#1E232B"]
            )
        ),
        isBuiltIn: true
    )

    public static func builtIn(id: String) -> PurahThemePack? {
        all.first { $0.id == id }
    }
}
