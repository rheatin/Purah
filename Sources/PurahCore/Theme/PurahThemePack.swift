import Foundation

private enum PurahThemeNumericSanitizer {
    static func unit(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, 0), 1)
    }

    static func strength(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, 0), 2)
    }

    static func length(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, 0), 256)
    }

    static func dimension(_ value: Double?, fallback: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return min(max(value, 0), 512)
    }
}

public enum PurahThemeMaterialPreset: String, Codable, Sendable, CaseIterable, Equatable {
    case liquidGlass = "liquidGlass"
    case frostedTonal = "frostedTonal"
    case mattePaper = "mattePaper"
    case slateNeon = "slateNeon"
    case neumorphicSoft = "neumorphicSoft"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .liquidGlass
    }
}

public enum PurahThemeTypographyStyle: String, Codable, Sendable, CaseIterable, Equatable {
    case rounded, sans, monospaced, serif

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .rounded
    }
}

public enum PurahThemeBorderStyle: String, Codable, Sendable, CaseIterable, Equatable {
    case refractiveDoubleRim = "refractiveDoubleRim"
    case razorHairline = "razorHairline"
    case bevelTactile = "bevelTactile"
    case runeAccent = "runeAccent"
    case neumorphicExtruded = "neumorphicExtruded"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .refractiveDoubleRim
    }
}

public enum PurahPodAccentPolicy: String, Codable, Sendable, CaseIterable, Equatable {
    case perPod, monochrome

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .perPod
    }
}

public struct PurahThemeGeometry: Codable, Sendable, Equatable {
    public var drawerOuterRadius: Double
    public var steppedOuterRadius: Double
    public var drawerPadding: Double
    public var cardRadius: Double
    public var controlRadius: Double
    public var borderWidth: Double

    public init(
        drawerOuterRadius: Double = 10,
        steppedOuterRadius: Double = 8,
        drawerPadding: Double = 10,
        cardRadius: Double = 8,
        controlRadius: Double = 6,
        borderWidth: Double = 0.8
    ) {
        self.drawerOuterRadius = drawerOuterRadius
        self.steppedOuterRadius = steppedOuterRadius
        self.drawerPadding = drawerPadding
        self.cardRadius = cardRadius
        self.controlRadius = controlRadius
        self.borderWidth = borderWidth
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            drawerOuterRadius: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .drawerOuterRadius),
                fallback: 10
            ),
            steppedOuterRadius: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .steppedOuterRadius),
                fallback: 8
            ),
            drawerPadding: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .drawerPadding),
                fallback: 10
            ),
            cardRadius: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .cardRadius),
                fallback: 8
            ),
            controlRadius: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .controlRadius),
                fallback: 6
            ),
            borderWidth: PurahThemeNumericSanitizer.dimension(
                try container.decodeIfPresent(Double.self, forKey: .borderWidth),
                fallback: 0.8
            )
        )
    }

    public func concentricInnerRadius(inset: Double, minimum: Double = 4) -> Double {
        max(minimum, drawerOuterRadius - max(0, inset))
    }
}

public struct PurahThemeTerminalPalette: Codable, Sendable, Equatable {
    public var foregroundHex: String
    public var caretHex: String
    public var selectionHex: String
    public var ansi16Hex: [String]

    public init(
        foregroundHex: String,
        caretHex: String,
        selectionHex: String,
        ansi16Hex: [String]
    ) {
        self.foregroundHex = foregroundHex
        self.caretHex = caretHex
        self.selectionHex = selectionHex
        self.ansi16Hex = ansi16Hex
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            foregroundHex: try container.decodeIfPresent(String.self, forKey: .foregroundHex) ?? "#FFFFFF",
            caretHex: try container.decodeIfPresent(String.self, forKey: .caretHex) ?? "#FFFFFF",
            selectionHex: try container.decodeIfPresent(String.self, forKey: .selectionHex) ?? "#888888",
            ansi16Hex: try container.decodeIfPresent([String].self, forKey: .ansi16Hex) ?? []
        )
    }

    public func normalizedANSI16(fallback: PurahThemeTerminalPalette) -> [String] {
        let safeFallback = (0..<16).map { index -> String in
            guard index < fallback.ansi16Hex.count, HexColor.parse(fallback.ansi16Hex[index]) != nil else {
                return fallback.foregroundHex
            }
            return fallback.ansi16Hex[index]
        }
        return (0..<16).map { index -> String in
            guard index < ansi16Hex.count, HexColor.parse(ansi16Hex[index]) != nil else {
                return safeFallback[index]
            }
            return ansi16Hex[index]
        }
    }
}

public struct PurahThemeVariant: Codable, Sendable, Equatable {
    public var surface0Hex: String
    public var surface1Hex: String
    public var surface2Hex: String
    public var surface3Hex: String
    public var surface4Hex: String
    public var drawerFillHex: String
    public var drawerFillOpacity: Double
    public var cardFillHex: String
    public var cardFillOpacity: Double
    public var controlFillHex: String
    public var controlFillOpacity: Double
    public var controlElevatedFillHex: String
    public var controlElevatedFillOpacity: Double
    public var hairlineBorderHex: String
    public var hairlineBorderOpacity: Double
    public var specularBorderHex: String
    public var specularBorderOpacity: Double
    public var primaryInkHex: String
    public var secondaryInkHex: String
    public var primaryAccentHex: String
    public var warningAccentHex: String
    public var dangerAccentHex: String
    public var successAccentHex: String
    public var auroraEnabled: Bool
    public var auroraStrength: Double
    public var glowEnabled: Bool
    public var glowStrength: Double
    public var shadowOpacity: Double
    public var shadowRadius: Double
    public var podPalette: [String: String]
    public var terminal: PurahThemeTerminalPalette

    public init(
        surface0Hex: String,
        surface1Hex: String,
        surface2Hex: String,
        surface3Hex: String,
        surface4Hex: String,
        drawerFillHex: String,
        drawerFillOpacity: Double,
        cardFillHex: String,
        cardFillOpacity: Double,
        controlFillHex: String,
        controlFillOpacity: Double,
        controlElevatedFillHex: String,
        controlElevatedFillOpacity: Double,
        hairlineBorderHex: String,
        hairlineBorderOpacity: Double,
        specularBorderHex: String,
        specularBorderOpacity: Double,
        primaryInkHex: String,
        secondaryInkHex: String,
        primaryAccentHex: String,
        warningAccentHex: String,
        dangerAccentHex: String,
        successAccentHex: String,
        auroraEnabled: Bool,
        auroraStrength: Double,
        glowEnabled: Bool,
        glowStrength: Double,
        shadowOpacity: Double,
        shadowRadius: Double,
        podPalette: [String: String],
        terminal: PurahThemeTerminalPalette
    ) {
        self.surface0Hex = surface0Hex
        self.surface1Hex = surface1Hex
        self.surface2Hex = surface2Hex
        self.surface3Hex = surface3Hex
        self.surface4Hex = surface4Hex
        self.drawerFillHex = drawerFillHex
        self.drawerFillOpacity = drawerFillOpacity
        self.cardFillHex = cardFillHex
        self.cardFillOpacity = cardFillOpacity
        self.controlFillHex = controlFillHex
        self.controlFillOpacity = controlFillOpacity
        self.controlElevatedFillHex = controlElevatedFillHex
        self.controlElevatedFillOpacity = controlElevatedFillOpacity
        self.hairlineBorderHex = hairlineBorderHex
        self.hairlineBorderOpacity = hairlineBorderOpacity
        self.specularBorderHex = specularBorderHex
        self.specularBorderOpacity = specularBorderOpacity
        self.primaryInkHex = primaryInkHex
        self.secondaryInkHex = secondaryInkHex
        self.primaryAccentHex = primaryAccentHex
        self.warningAccentHex = warningAccentHex
        self.dangerAccentHex = dangerAccentHex
        self.successAccentHex = successAccentHex
        self.auroraEnabled = auroraEnabled
        self.auroraStrength = auroraStrength
        self.glowEnabled = glowEnabled
        self.glowStrength = glowStrength
        self.shadowOpacity = shadowOpacity
        self.shadowRadius = shadowRadius
        self.podPalette = podPalette
        self.terminal = terminal
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            surface0Hex: try container.decodeIfPresent(String.self, forKey: .surface0Hex) ?? "#000000",
            surface1Hex: try container.decodeIfPresent(String.self, forKey: .surface1Hex) ?? "#101010",
            surface2Hex: try container.decodeIfPresent(String.self, forKey: .surface2Hex) ?? "#171717",
            surface3Hex: try container.decodeIfPresent(String.self, forKey: .surface3Hex) ?? "#202020",
            surface4Hex: try container.decodeIfPresent(String.self, forKey: .surface4Hex) ?? "#282828",
            drawerFillHex: try container.decodeIfPresent(String.self, forKey: .drawerFillHex) ?? "#141414",
            drawerFillOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .drawerFillOpacity),
                fallback: 0.78
            ),
            cardFillHex: try container.decodeIfPresent(String.self, forKey: .cardFillHex) ?? "#1A1A1A",
            cardFillOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .cardFillOpacity),
                fallback: 0.86
            ),
            controlFillHex: try container.decodeIfPresent(String.self, forKey: .controlFillHex) ?? "#202020",
            controlFillOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .controlFillOpacity),
                fallback: 0.82
            ),
            controlElevatedFillHex: try container.decodeIfPresent(String.self, forKey: .controlElevatedFillHex) ?? "#252525",
            controlElevatedFillOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .controlElevatedFillOpacity),
                fallback: 0.88
            ),
            hairlineBorderHex: try container.decodeIfPresent(String.self, forKey: .hairlineBorderHex) ?? "#FFFFFF",
            hairlineBorderOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .hairlineBorderOpacity),
                fallback: 0.16
            ),
            specularBorderHex: try container.decodeIfPresent(String.self, forKey: .specularBorderHex) ?? "#FFFFFF",
            specularBorderOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .specularBorderOpacity),
                fallback: 0.22
            ),
            primaryInkHex: try container.decodeIfPresent(String.self, forKey: .primaryInkHex) ?? "#FFFFFF",
            secondaryInkHex: try container.decodeIfPresent(String.self, forKey: .secondaryInkHex) ?? "#AAAAAA",
            primaryAccentHex: try container.decodeIfPresent(String.self, forKey: .primaryAccentHex) ?? "#2F6FED",
            warningAccentHex: try container.decodeIfPresent(String.self, forKey: .warningAccentHex) ?? "#FF9F0A",
            dangerAccentHex: try container.decodeIfPresent(String.self, forKey: .dangerAccentHex) ?? "#FF3B30",
            successAccentHex: try container.decodeIfPresent(String.self, forKey: .successAccentHex) ?? "#30D158",
            auroraEnabled: try container.decodeIfPresent(Bool.self, forKey: .auroraEnabled) ?? false,
            auroraStrength: PurahThemeNumericSanitizer.strength(
                try container.decodeIfPresent(Double.self, forKey: .auroraStrength),
                fallback: 0.2
            ),
            glowEnabled: try container.decodeIfPresent(Bool.self, forKey: .glowEnabled) ?? false,
            glowStrength: PurahThemeNumericSanitizer.strength(
                try container.decodeIfPresent(Double.self, forKey: .glowStrength),
                fallback: 0.2
            ),
            shadowOpacity: PurahThemeNumericSanitizer.unit(
                try container.decodeIfPresent(Double.self, forKey: .shadowOpacity),
                fallback: 0.24
            ),
            shadowRadius: PurahThemeNumericSanitizer.length(
                try container.decodeIfPresent(Double.self, forKey: .shadowRadius),
                fallback: 28
            ),
            podPalette: try container.decodeIfPresent([String:String].self, forKey: .podPalette) ?? [:],
            terminal: try container.decodeIfPresent(PurahThemeTerminalPalette.self, forKey: .terminal) ?? PurahThemeTerminalPalette(
                foregroundHex: "#FFFFFF",
                caretHex: "#FFFFFF",
                selectionHex: "#888888",
                ansi16Hex: []
            )
        )
    }
}

public struct PurahThemePack: Identifiable, Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var id: String
    public var name: String
    public var author: String
    public var version: String
    public var summary: String
    public var materialPreset: PurahThemeMaterialPreset
    public var borderStyle: PurahThemeBorderStyle
    public var typographyStyle: PurahThemeTypographyStyle
    public var podAccentPolicy: PurahPodAccentPolicy
    public var geometry: PurahThemeGeometry
    public var typography: PurahThemeTypography
    public var physics: PurahThemeSurfacePhysics
    public var surfaceSpec: PurahThemeSurfaceSpec?
    public var bundledFonts: [String]?
    public var customizableSettings: [PurahThemeSettingDescriptor]?
    public var dark: PurahThemeVariant?
    public var light: PurahThemeVariant?
    public var isBuiltIn: Bool
    public var usesSystemSemanticPalette: Bool

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, name, author, version, summary
        case materialPreset, borderStyle, typographyStyle, podAccentPolicy, geometry
        case typography, physics, surfaceSpec, bundledFonts, customizableSettings
        case dark, light
        case usesSystemSemanticPalette
    }

    public init(
        schemaVersion: Int = 2,
        id: String,
        name: String,
        author: String = "Community",
        version: String = "1.0.0",
        summary: String = "",
        materialPreset: PurahThemeMaterialPreset,
        borderStyle: PurahThemeBorderStyle,
        typographyStyle: PurahThemeTypographyStyle,
        podAccentPolicy: PurahPodAccentPolicy,
        geometry: PurahThemeGeometry = .init(),
        typography: PurahThemeTypography = .default,
        physics: PurahThemeSurfacePhysics? = nil,
        surfaceSpec: PurahThemeSurfaceSpec? = nil,
        bundledFonts: [String]? = nil,
        customizableSettings: [PurahThemeSettingDescriptor]? = nil,
        dark: PurahThemeVariant?,
        light: PurahThemeVariant?,
        isBuiltIn: Bool = false,
        usesSystemSemanticPalette: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.author = author
        self.version = version
        self.summary = summary
        self.materialPreset = materialPreset
        self.borderStyle = borderStyle
        self.typographyStyle = typographyStyle
        self.podAccentPolicy = podAccentPolicy
        self.geometry = geometry
        self.typography = typography
        self.physics = physics ?? PurahThemeSurfacePhysics.defaultPhysics(for: materialPreset)
        self.surfaceSpec = surfaceSpec
        self.bundledFonts = bundledFonts
        self.customizableSettings = customizableSettings
        self.dark = dark
        self.light = light
        self.isBuiltIn = isBuiltIn
        self.usesSystemSemanticPalette = usesSystemSemanticPalette
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedMaterialPreset = try container.decodeIfPresent(PurahThemeMaterialPreset.self, forKey: .materialPreset) ?? .liquidGlass
        self.init(
            schemaVersion: try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1,
            id: try container.decodeIfPresent(String.self, forKey: .id) ?? "",
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? "",
            author: try container.decodeIfPresent(String.self, forKey: .author) ?? "Community",
            version: try container.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0",
            summary: try container.decodeIfPresent(String.self, forKey: .summary) ?? "",
            materialPreset: decodedMaterialPreset,
            borderStyle: try container.decodeIfPresent(PurahThemeBorderStyle.self, forKey: .borderStyle) ?? .refractiveDoubleRim,
            typographyStyle: try container.decodeIfPresent(PurahThemeTypographyStyle.self, forKey: .typographyStyle) ?? .rounded,
            podAccentPolicy: try container.decodeIfPresent(PurahPodAccentPolicy.self, forKey: .podAccentPolicy) ?? .perPod,
            geometry: try container.decodeIfPresent(PurahThemeGeometry.self, forKey: .geometry) ?? .init(),
            typography: try container.decodeIfPresent(PurahThemeTypography.self, forKey: .typography) ?? .default,
            physics: try container.decodeIfPresent(PurahThemeSurfacePhysics.self, forKey: .physics)
                ?? PurahThemeSurfacePhysics.defaultPhysics(for: decodedMaterialPreset),
            surfaceSpec: try container.decodeIfPresent(PurahThemeSurfaceSpec.self, forKey: .surfaceSpec),
            bundledFonts: try container.decodeIfPresent([String].self, forKey: .bundledFonts),
            customizableSettings: try container.decodeIfPresent([PurahThemeSettingDescriptor].self, forKey: .customizableSettings),
            dark: try container.decodeIfPresent(PurahThemeVariant.self, forKey: .dark),
            light: try container.decodeIfPresent(PurahThemeVariant.self, forKey: .light),
            isBuiltIn: false,
            usesSystemSemanticPalette: try container.decodeIfPresent(
                Bool.self,
                forKey: .usesSystemSemanticPalette
            ) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(author, forKey: .author)
        try container.encode(version, forKey: .version)
        try container.encode(summary, forKey: .summary)
        try container.encode(materialPreset, forKey: .materialPreset)
        try container.encode(borderStyle, forKey: .borderStyle)
        try container.encode(typographyStyle, forKey: .typographyStyle)
        try container.encode(podAccentPolicy, forKey: .podAccentPolicy)
        try container.encode(geometry, forKey: .geometry)
        try container.encode(typography, forKey: .typography)
        try container.encode(physics, forKey: .physics)
        try container.encodeIfPresent(surfaceSpec, forKey: .surfaceSpec)
        try container.encodeIfPresent(bundledFonts, forKey: .bundledFonts)
        try container.encodeIfPresent(customizableSettings, forKey: .customizableSettings)
        try container.encodeIfPresent(dark, forKey: .dark)
        try container.encodeIfPresent(light, forKey: .light)
        try container.encode(usesSystemSemanticPalette, forKey: .usesSystemSemanticPalette)
    }

    /// Returns the orthogonal `PurahThemeSurfaceSpec` for this theme pack, using any
    /// explicitly authored `surfaceSpec` or deterministically synthesizing one from legacy
    /// `(materialPreset, borderStyle, geometry, physics)`, and optionally applying user
    /// tactility overrides.
    public func resolvedSurfaceSpec(override: PurahThemeUserOverride? = nil) -> PurahThemeSurfaceSpec {
        let overriddenPack = override.map { $0.applying(to: self) } ?? self
        return overriddenPack.surfaceSpec ?? PurahThemeSurfaceSpec.synthesized(
            materialPreset: overriddenPack.materialPreset,
            borderStyle: overriddenPack.borderStyle,
            geometry: overriddenPack.geometry,
            physics: overriddenPack.physics
        )
    }

    public var supportedAppearances: [AppAppearanceMode] {
        [.dark, .light].filter { mode in
            switch mode {
            case .dark: return dark != nil
            case .light: return light != nil
            case .system: return false
            }
        }
    }

    /// Non-nil when a theme pack defines only a single polarity (`dark` only or `light` only),
    /// locking the interface appearance to that polarity regardless of system/user toggle.
    public var fixedAppearanceMode: AppAppearanceMode? {
        if dark != nil && light == nil { return .dark }
        if light != nil && dark == nil { return .light }
        return nil
    }

    public func resolvedVariant(forDark isDark: Bool, fallback: PurahThemePack = BuiltInThemePacks.liquidNative) -> PurahThemeVariant {
        let preferred = isDark ? (dark ?? light) : (light ?? dark)
        let fallbackVariant = isDark ? fallback.dark : fallback.light
        return preferred ?? fallbackVariant ?? (fallback.dark ?? fallback.light)
            ?? (isDark ? BuiltInThemePacks.liquidNative.dark : BuiltInThemePacks.liquidNative.light)!
    }

    public func previewSwatches(forDark isDark: Bool) -> [String] {
        let variant = resolvedVariant(forDark: isDark)
        return [
            variant.surface0Hex,
            variant.surface2Hex,
            variant.drawerFillHex,
            variant.primaryAccentHex,
            variant.primaryInkHex
        ]
    }
}
