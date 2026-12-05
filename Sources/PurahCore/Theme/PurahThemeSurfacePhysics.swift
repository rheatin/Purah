import Foundation

public enum PurahThemeBackdropMode: String, Codable, Sendable, CaseIterable, Equatable {
    case hudGlass = "hudGlass"
    case frostedMaterial = "frostedMaterial"
    case opaqueMatte = "opaqueMatte"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .hudGlass
    }
}

public enum PurahThemeGrainKind: String, Codable, Sendable, CaseIterable, Equatable {
    case none = "none"
    case anodizedMetal = "anodizedMetal"
    case cottonPaper = "cottonPaper"
    case etchedSlate = "etchedSlate"
    case ceramicMatte = "ceramicMatte"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
    }
}

public enum PurahThemeRailFinish: String, Codable, Sendable, CaseIterable, Equatable {
    case glassSheath = "glassSheath"
    case machinedMetal = "machinedMetal"
    case etchedRunes = "etchedRunes"
    case paperBookmark = "paperBookmark"
    case moldedSilicone = "moldedSilicone"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .glassSheath
    }
}

public struct PurahThemeSurfacePhysics: Codable, Sendable, Equatable {
    public var backdropMode: PurahThemeBackdropMode
    public var topLightSheenStrength: Double
    public var grainKind: PurahThemeGrainKind
    public var grainIntensity: Double
    public var grainScale: Double
    public var elevatedSpecularStrength: Double
    public var elevatedBottomShadowStrength: Double
    public var recessedInnerShadowStrength: Double
    public var railFinish: PurahThemeRailFinish

    public init(
        backdropMode: PurahThemeBackdropMode = .hudGlass,
        topLightSheenStrength: Double = 0.42,
        grainKind: PurahThemeGrainKind = .none,
        grainIntensity: Double = 0.0,
        grainScale: Double = 1.0,
        elevatedSpecularStrength: Double = 0.72,
        elevatedBottomShadowStrength: Double = 0.36,
        recessedInnerShadowStrength: Double = 0.42,
        railFinish: PurahThemeRailFinish = .glassSheath
    ) {
        self.backdropMode = backdropMode
        self.topLightSheenStrength = Self.clampUnit(topLightSheenStrength)
        self.grainKind = grainKind
        self.grainIntensity = Self.clampUnit(grainIntensity)
        self.grainScale = min(max(grainScale, 0.5), 2.0)
        self.elevatedSpecularStrength = Self.clampUnit(elevatedSpecularStrength)
        self.elevatedBottomShadowStrength = Self.clampUnit(elevatedBottomShadowStrength)
        self.recessedInnerShadowStrength = Self.clampUnit(recessedInnerShadowStrength)
        self.railFinish = railFinish
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            backdropMode: try container.decodeIfPresent(PurahThemeBackdropMode.self, forKey: .backdropMode) ?? .hudGlass,
            topLightSheenStrength: try container.decodeIfPresent(Double.self, forKey: .topLightSheenStrength) ?? 0.42,
            grainKind: try container.decodeIfPresent(PurahThemeGrainKind.self, forKey: .grainKind) ?? .none,
            grainIntensity: try container.decodeIfPresent(Double.self, forKey: .grainIntensity) ?? 0.0,
            grainScale: try container.decodeIfPresent(Double.self, forKey: .grainScale) ?? 1.0,
            elevatedSpecularStrength: try container.decodeIfPresent(Double.self, forKey: .elevatedSpecularStrength) ?? 0.72,
            elevatedBottomShadowStrength: try container.decodeIfPresent(Double.self, forKey: .elevatedBottomShadowStrength) ?? 0.36,
            recessedInnerShadowStrength: try container.decodeIfPresent(Double.self, forKey: .recessedInnerShadowStrength) ?? 0.42,
            railFinish: try container.decodeIfPresent(PurahThemeRailFinish.self, forKey: .railFinish) ?? .glassSheath
        )
    }

    public static func defaultPhysics(for preset: PurahThemeMaterialPreset) -> PurahThemeSurfacePhysics {
        switch preset {
        case .liquidGlass:
            return PurahThemeSurfacePhysics(
                backdropMode: .hudGlass,
                topLightSheenStrength: 0.42,
                grainKind: .none,
                grainIntensity: 0.0,
                grainScale: 1.0,
                elevatedSpecularStrength: 0.72,
                elevatedBottomShadowStrength: 0.36,
                recessedInnerShadowStrength: 0.42,
                railFinish: .glassSheath
            )
        case .frostedTonal:
            return PurahThemeSurfacePhysics(
                backdropMode: .frostedMaterial,
                topLightSheenStrength: 0.64,
                grainKind: .anodizedMetal,
                grainIntensity: 0.52,
                grainScale: 1.0,
                elevatedSpecularStrength: 0.78,
                elevatedBottomShadowStrength: 0.68,
                recessedInnerShadowStrength: 0.82,
                railFinish: .machinedMetal
            )
        case .slateNeon:
            return PurahThemeSurfacePhysics(
                backdropMode: .frostedMaterial,
                topLightSheenStrength: 0.48,
                grainKind: .etchedSlate,
                grainIntensity: 0.58,
                grainScale: 1.0,
                elevatedSpecularStrength: 0.65,
                elevatedBottomShadowStrength: 0.60,
                recessedInnerShadowStrength: 0.68,
                railFinish: .etchedRunes
            )
        case .mattePaper:
            return PurahThemeSurfacePhysics(
                backdropMode: .opaqueMatte,
                topLightSheenStrength: 0.56,
                grainKind: .cottonPaper,
                grainIntensity: 0.65,
                grainScale: 1.0,
                elevatedSpecularStrength: 0.80,
                elevatedBottomShadowStrength: 0.62,
                recessedInnerShadowStrength: 0.72,
                railFinish: .paperBookmark
            )
        case .neumorphicSoft:
            return PurahThemeSurfacePhysics(
                backdropMode: .opaqueMatte,
                topLightSheenStrength: 0.50,
                grainKind: .ceramicMatte,
                grainIntensity: 0.36,
                grainScale: 1.0,
                elevatedSpecularStrength: 0.90,
                elevatedBottomShadowStrength: 0.86,
                recessedInnerShadowStrength: 0.90,
                railFinish: .moldedSilicone
            )
        }
    }

    private static func clampUnit(_ value: Double) -> Double {
        min(max(value, 0.0), 1.0)
    }
}

public enum PurahThemeSettingKey: String, Codable, Sendable, CaseIterable, Equatable, Identifiable {
    case grainIntensity = "grainIntensity"
    case topLightSheenStrength = "topLightSheenStrength"
    case elevatedSpecularStrength = "elevatedSpecularStrength"
    case recessedInnerShadowStrength = "recessedInnerShadowStrength"
    case drawerFillOpacity = "drawerFillOpacity"
    case auroraStrength = "auroraStrength"
    case glowStrength = "glowStrength"
    case borderWidth = "borderWidth"

    public var id: String { rawValue }
}

public struct PurahThemeSettingDescriptor: Identifiable, Codable, Sendable, Equatable {
    public var id: String { key.rawValue }
    public var key: PurahThemeSettingKey
    public var title: String
    public var minValue: Double
    public var maxValue: Double
    public var step: Double

    private enum CodingKeys: String, CodingKey {
        case key, title, minValue, maxValue, step
    }

    public init(
        key: PurahThemeSettingKey,
        title: String,
        minValue: Double,
        maxValue: Double,
        step: Double = 0.05
    ) {
        self.key = key
        self.title = title
        self.minValue = minValue
        self.maxValue = max(minValue, maxValue)
        self.step = max(step, 0.001)
    }

    public static func defaultDescriptors(for pack: PurahThemePack) -> [PurahThemeSettingDescriptor] {
        if let custom = pack.customizableSettings, !custom.isEmpty {
            return custom
        }
        let minOpacity = pack.resolvedSurfaceSpec().backdropMode == .opaqueMatte ? 0.82 : 0.40
        return [
            PurahThemeSettingDescriptor(
                key: .topLightSheenStrength,
                title: "theme.tactility.topLightSheen",
                minValue: 0.0,
                maxValue: 1.0,
                step: 0.01
            ),
            PurahThemeSettingDescriptor(
                key: .elevatedSpecularStrength,
                title: "theme.tactility.elevatedSpecular",
                minValue: 0.0,
                maxValue: 1.0,
                step: 0.01
            ),
            PurahThemeSettingDescriptor(
                key: .drawerFillOpacity,
                title: "theme.tactility.drawerFillOpacity",
                minValue: minOpacity,
                maxValue: 1.0,
                step: 0.01
            ),
            PurahThemeSettingDescriptor(
                key: .recessedInnerShadowStrength,
                title: "theme.tactility.recessedShadow",
                minValue: 0.0,
                maxValue: 1.0,
                step: 0.01
            ),
            PurahThemeSettingDescriptor(
                key: .grainIntensity,
                title: "theme.tactility.grainIntensity",
                minValue: 0.0,
                maxValue: 1.0,
                step: 0.01
            )
        ]
    }
}

public struct PurahThemeUserOverride: Codable, Sendable, Equatable {
    public var values: [PurahThemeSettingKey: Double]

    public init(values: [PurahThemeSettingKey: Double] = [:]) {
        self.values = values
    }

    public var isEmpty: Bool { values.isEmpty }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawMap = try container.decode([String: Double].self)
        var parsed: [PurahThemeSettingKey: Double] = [:]
        for (rawKey, rawValue) in rawMap {
            if let key = PurahThemeSettingKey(rawValue: rawKey), rawValue.isFinite {
                parsed[key] = rawValue
            }
        }
        self.values = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let rawMap = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
        try container.encode(rawMap)
    }

    public func value(for key: PurahThemeSettingKey, in pack: PurahThemePack, isDark: Bool) -> Double {
        if let overridden = values[key] {
            return clampedValue(overridden, for: key)
        }
        return Self.baseValue(for: key, in: pack, isDark: isDark)
    }

    public static func baseValue(for key: PurahThemeSettingKey, in pack: PurahThemePack, isDark: Bool) -> Double {
        let variant = pack.resolvedVariant(forDark: isDark)
        switch key {
        case .grainIntensity:
            return pack.surfaceSpec?.texture.intensity ?? pack.physics.grainIntensity
        case .topLightSheenStrength:
            return pack.surfaceSpec?.topLightSheenStrength ?? pack.physics.topLightSheenStrength
        case .elevatedSpecularStrength:
            return pack.physics.elevatedSpecularStrength
        case .recessedInnerShadowStrength:
            return pack.physics.recessedInnerShadowStrength
        case .drawerFillOpacity:
            return variant.drawerFillOpacity
        case .auroraStrength:
            return variant.auroraStrength
        case .glowStrength:
            return variant.glowStrength
        case .borderWidth:
            return pack.geometry.borderWidth
        }
    }

    public func applying(to pack: PurahThemePack) -> PurahThemePack {
        guard !values.isEmpty else { return pack }
        var copy = pack
        let isOpaqueMatte = (pack.surfaceSpec?.backdropMode ?? pack.physics.backdropMode) == .opaqueMatte
        for (key, rawValue) in values {
            let value = clampedValue(rawValue, for: key)
            switch key {
            case .grainIntensity:
                copy.physics.grainIntensity = value
                if value > 0.001 && copy.physics.grainKind == .none {
                    copy.physics.grainKind = .anodizedMetal
                }
            case .topLightSheenStrength:
                copy.physics.topLightSheenStrength = value
            case .elevatedSpecularStrength:
                copy.physics.elevatedSpecularStrength = value
            case .recessedInnerShadowStrength:
                copy.physics.recessedInnerShadowStrength = value
            case .drawerFillOpacity:
                let clampedOpacity = isOpaqueMatte ? max(value, 0.82) : value
                copy.dark?.drawerFillOpacity = clampedOpacity
                copy.light?.drawerFillOpacity = clampedOpacity
            case .auroraStrength:
                copy.dark?.auroraStrength = value
                copy.light?.auroraStrength = value
                if value > 0.001 {
                    copy.dark?.auroraEnabled = true
                    copy.light?.auroraEnabled = true
                }
            case .glowStrength:
                copy.dark?.glowStrength = value
                copy.light?.glowStrength = value
                if value > 0.001 {
                    copy.dark?.glowEnabled = true
                    copy.light?.glowEnabled = true
                }
            case .borderWidth:
                copy.geometry.borderWidth = value
            }
        }
        if let existingSpec = pack.surfaceSpec {
            copy.surfaceSpec = existingSpec.applying(
                override: self,
                basePhysics: pack.physics,
                baseBorderWidth: pack.geometry.borderWidth
            )
        }
        return copy
    }

    private func clampedValue(_ value: Double, for key: PurahThemeSettingKey) -> Double {
        switch key {
        case .drawerFillOpacity:
            return min(max(value, 0.35), 1.0)
        case .borderWidth:
            return min(max(value, 0.4), 2.5)
        case .grainIntensity, .topLightSheenStrength, .elevatedSpecularStrength,
             .recessedInnerShadowStrength, .auroraStrength, .glowStrength:
            return min(max(value, 0.0), 1.0)
        }
    }
}
