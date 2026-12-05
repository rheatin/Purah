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
