import Foundation

public enum BuiltInThemePacks {
    public static let all: [PurahThemePack] = [
        liquidNative,
        obsidianMono,
        sheikahSlate,
        daylightPaper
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
        id: "liquid-native",
        name: "Liquid Native",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Purah's polished frosted-glass foundation.",
        materialPreset: .liquidGlass,
        borderStyle: .refractiveDoubleRim,
        typographyStyle: .rounded,
        podAccentPolicy: .perPod,
        dark: PurahThemeVariant(
            surface0Hex: "#131920", surface1Hex: "#1A222B", surface2Hex: "#222C36", surface3Hex: "#2A3541", surface4Hex: "#323E4C",
            drawerFillHex: "#151A23", drawerFillOpacity: 0.78,
            cardFillHex: "#1B222D", cardFillOpacity: 0.86,
            controlFillHex: "#222C36", controlFillOpacity: 0.82,
            controlElevatedFillHex: "#283241", controlElevatedFillOpacity: 0.88,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.16,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.28,
            primaryInkHex: "#EEF3F7", secondaryInkHex: "#A7B2BC", primaryAccentHex: "#2F6FED",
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
        isBuiltIn: true
    )

    public static let obsidianMono = PurahThemePack(
        id: "obsidian-mono",
        name: "Obsidian Mono",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Linear and Raycast precision monochrome.",
        materialPreset: .frostedTonal,
        borderStyle: .razorHairline,
        typographyStyle: .sans,
        podAccentPolicy: .monochrome,
        geometry: .init(drawerOuterRadius: 6, steppedOuterRadius: 5, drawerPadding: 10, cardRadius: 5, controlRadius: 4, borderWidth: 1.0),
        typography: .init(displayFontFamily: "Helvetica Neue", bodyFontFamily: nil, monoFontFamily: "SF Mono", cjkFontFamily: nil, titleTracking: -0.25, labelTracking: 1.0, uppercaseSectionLabels: true),
        dark: PurahThemeVariant(
            surface0Hex: "#090A0D", surface1Hex: "#111318", surface2Hex: "#181B22", surface3Hex: "#1F2229", surface4Hex: "#24272E",
            drawerFillHex: "#111318", drawerFillOpacity: 0.94,
            cardFillHex: "#181B22", cardFillOpacity: 0.96,
            controlFillHex: "#181B22", controlFillOpacity: 0.92,
            controlElevatedFillHex: "#1F2229", controlElevatedFillOpacity: 0.96,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.10,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.08,
            primaryInkHex: "#F4F4F4", secondaryInkHex: "#A9ABAE", primaryAccentHex: "#D6D8DB",
            warningAccentHex: "#E0A53D", dangerAccentHex: "#F26460", successAccentHex: "#55B36E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.38, shadowRadius: 14, podPalette: [:],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#F4F4F4", caretHex: "#D6D8DB", selectionHex: "#FFFFFF22",
                ansi16Hex: ["#0B0C0F","#C75450","#5C9A61","#B5893E","#5C7CBA","#8A6AB8","#5F9EA0","#A9ABAE","#6A6E76","#D76F6B","#7DB881","#D3A559","#7D9BD3","#A98BC7","#79C0C3","#F4F4F4"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#F5F6F8", surface1Hex: "#ECEDF0", surface2Hex: "#E5E7EB", surface3Hex: "#DFE2E6", surface4Hex: "#D9DCE1",
            drawerFillHex: "#FFFFFF", drawerFillOpacity: 0.94,
            cardFillHex: "#ECEDF0", cardFillOpacity: 0.96,
            controlFillHex: "#E5E7EB", controlFillOpacity: 0.92,
            controlElevatedFillHex: "#FFFFFF", controlElevatedFillOpacity: 0.96,
            hairlineBorderHex: "#171717", hairlineBorderOpacity: 0.12,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.20,
            primaryInkHex: "#171717", secondaryInkHex: "#5D5F62", primaryAccentHex: "#2B2B2B",
            warningAccentHex: "#B45309", dangerAccentHex: "#991B1B", successAccentHex: "#166534",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.08, shadowRadius: 10, podPalette: [:],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#171717", caretHex: "#2B2B2B", selectionHex: "#17171718",
                ansi16Hex: ["#171717","#8C2F2C","#3D6D40","#865B26","#3E5C88","#5F4E86","#44696B","#5D5F62","#7C7E81","#A64441","#547F57","#9E6B31","#4F6B9C","#7C68A6","#5B8A8D","#171717"]
            )
        ),
        isBuiltIn: true
    )

    public static let sheikahSlate = PurahThemePack(
        id: "sheikah-slate",
        name: "Sheikah Slate",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Ancient rune glow with Guardian amber.",
        materialPreset: .slateNeon,
        borderStyle: .runeAccent,
        typographyStyle: .monospaced,
        podAccentPolicy: .perPod,
        geometry: .init(drawerOuterRadius: 12, steppedOuterRadius: 8, drawerPadding: 12, cardRadius: 7, controlRadius: 5, borderWidth: 1.2),
        typography: .init(displayFontFamily: "Menlo", bodyFontFamily: nil, monoFontFamily: "Menlo", cjkFontFamily: nil, titleTracking: 0.7, labelTracking: 1.3, uppercaseSectionLabels: true),
        dark: PurahThemeVariant(
            surface0Hex: "#0A101B", surface1Hex: "#0D1626", surface2Hex: "#122036", surface3Hex: "#172842", surface4Hex: "#1E3354",
            drawerFillHex: "#0B1220", drawerFillOpacity: 0.82,
            cardFillHex: "#0F1B2C", cardFillOpacity: 0.88,
            controlFillHex: "#142439", controlFillOpacity: 0.84,
            controlElevatedFillHex: "#1A2E49", controlElevatedFillOpacity: 0.90,
            hairlineBorderHex: "#00F5D4", hairlineBorderOpacity: 0.24,
            specularBorderHex: "#00F5D4", specularBorderOpacity: 0.55,
            primaryInkHex: "#EAF6F2", secondaryInkHex: "#7FA3A8", primaryAccentHex: "#00F5D4",
            warningAccentHex: "#FF9F0A", dangerAccentHex: "#F06458", successAccentHex: "#00C2A8",
            auroraEnabled: true, auroraStrength: 0.24, glowEnabled: true, glowStrength: 0.48,
            shadowOpacity: 0.52, shadowRadius: 32,
            podPalette: [
                "ai": "#00F5D4", "calendar": "#5EB0F2", "clipboard": "#31D9A4", "shelf": "#00C2A8",
                "vitals": "#FF9F0A", "music": "#A479E9", "notes": "#7FA3A8", "scripts": "#FFC65C",
                "terminal": "#51E6DB", "todo": "#5EB0F2"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#EAF6F2", caretHex: "#00F5D4", selectionHex: "#00F5D444",
                ansi16Hex: ["#0A101B","#F96A5B","#31D9A4","#FFC65C","#5EB0F2","#A479E9","#21D9CF","#9DB1B8","#667F8D","#FF8C7D","#58E5B6","#FFD880","#85C5FF","#BB93F2","#51E6DB","#EAF6F2"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#EEF3F7", surface1Hex: "#E7EDF3", surface2Hex: "#DFE7EF", surface3Hex: "#D6E0EA", surface4Hex: "#CCD8E4",
            drawerFillHex: "#FFFFFF", drawerFillOpacity: 0.86,
            cardFillHex: "#F3F8FA", cardFillOpacity: 0.90,
            controlFillHex: "#E6EEF2", controlFillOpacity: 0.88,
            controlElevatedFillHex: "#FFFFFF", controlElevatedFillOpacity: 0.94,
            hairlineBorderHex: "#007A6E", hairlineBorderOpacity: 0.22,
            specularBorderHex: "#00F5D4", specularBorderOpacity: 0.24,
            primaryInkHex: "#082430", secondaryInkHex: "#476B75", primaryAccentHex: "#007A6E",
            warningAccentHex: "#B45309", dangerAccentHex: "#A02A22", successAccentHex: "#005E52",
            auroraEnabled: true, auroraStrength: 0.14, glowEnabled: true, glowStrength: 0.20,
            shadowOpacity: 0.20, shadowRadius: 26,
            podPalette: [
                "ai": "#007A6E", "calendar": "#245D8F", "clipboard": "#0F5B5C", "shelf": "#267550",
                "vitals": "#B45309", "music": "#4B2F79", "notes": "#476B75", "scripts": "#7B4B09",
                "terminal": "#2C7071", "todo": "#1A4D7C"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#082430", caretHex: "#007A6E", selectionHex: "#00F5D444",
                ansi16Hex: ["#082430","#8F2520","#1B5E42","#7B4B09","#1A4D7C","#4B2F79","#0F5B5C","#476B75","#5A737D","#A93129","#267550","#8B5B10","#245D8F","#5D3E90","#2C7071","#082430"]
            )
        ),
        isBuiltIn: true
    )

    public static let daylightPaper = PurahThemePack(
        id: "daylight-paper",
        name: "Daylight Paper",
        author: "Project Purah",
        version: "1.0.0",
        summary: "Warm tactile studio surfaces with beveled controls.",
        materialPreset: .mattePaper,
        borderStyle: .bevelTactile,
        typographyStyle: .serif,
        podAccentPolicy: .perPod,
        geometry: .init(drawerOuterRadius: 10, steppedOuterRadius: 7, drawerPadding: 12, cardRadius: 7, controlRadius: 5, borderWidth: 1.0),
        typography: .init(displayFontFamily: "New York", bodyFontFamily: nil, monoFontFamily: "SF Mono", cjkFontFamily: "Songti SC", titleTracking: 0.15, labelTracking: 0.5, uppercaseSectionLabels: false),
        dark: PurahThemeVariant(
            surface0Hex: "#181614", surface1Hex: "#1F1C18", surface2Hex: "#23201D", surface3Hex: "#2B2723", surface4Hex: "#332E28",
            drawerFillHex: "#1B1916", drawerFillOpacity: 0.96,
            cardFillHex: "#23201D", cardFillOpacity: 0.96,
            controlFillHex: "#2B2723", controlFillOpacity: 0.92,
            controlElevatedFillHex: "#332E28", controlElevatedFillOpacity: 0.95,
            hairlineBorderHex: "#E8DCCE", hairlineBorderOpacity: 0.14,
            specularBorderHex: "#E8DCCE", specularBorderOpacity: 0.10,
            primaryInkHex: "#F2ECE3", secondaryInkHex: "#B3AA9E", primaryAccentHex: "#C14D21",
            warningAccentHex: "#D8A03D", dangerAccentHex: "#EE6B5D", successAccentHex: "#55B88A",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.42, shadowRadius: 24,
            podPalette: [
                "ai": "#A57BC8", "calendar": "#75A0D6", "clipboard": "#62B0A3", "shelf": "#66A878",
                "vitals": "#3F8F6D", "music": "#C14D21", "notes": "#D3A154", "scripts": "#D8A03D",
                "terminal": "#D8A03D", "todo": "#A93428"
            ],
            terminal: PurahThemeTerminalPalette(
                foregroundHex: "#F2ECE3", caretHex: "#C14D21", selectionHex: "#C14D2144",
                ansi16Hex: ["#181614","#E06A5B","#66A878","#D3A154","#75A0D6","#A57BC8","#62B0A3","#B3AA9E","#6E685F","#F08779","#7FBF90","#DDB268","#88B1E5","#BC8FDC","#76C4B8","#F2ECE3"]
            )
        ),
        light: PurahThemeVariant(
            surface0Hex: "#F5F2EB", surface1Hex: "#FFFFFF", surface2Hex: "#F0EBE2", surface3Hex: "#E7E1D6", surface4Hex: "#DED7C9",
            drawerFillHex: "#FFFFFF", drawerFillOpacity: 0.96,
            cardFillHex: "#F7F3EC", cardFillOpacity: 0.96,
            controlFillHex: "#F0EBE2", controlFillOpacity: 0.94,
            controlElevatedFillHex: "#FFFFFF", controlElevatedFillOpacity: 0.98,
            hairlineBorderHex: "#48382B", hairlineBorderOpacity: 0.20,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.70,
            primaryInkHex: "#221D18", secondaryInkHex: "#635A4F", primaryAccentHex: "#A23B14",
            warningAccentHex: "#8A5B0A", dangerAccentHex: "#8C261C", successAccentHex: "#1F6B4E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.10, shadowRadius: 14,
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

    public static func builtIn(id: String) -> PurahThemePack? {
        all.first { $0.id == id }
    }
}
