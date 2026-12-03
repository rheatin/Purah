import Foundation
import CoreGraphics

// MARK: - Surface Slot & Chrome Override Vocabulary

public enum PurahThemeSurfaceSlot: String, Codable, Sendable, CaseIterable, Equatable {
    case drawerContainer = "drawerContainer"
    case elevatedCard = "elevatedCard"
    case recessedWell = "recessedWell"
    case tactileButton = "tactileButton"
    case railBar = "railBar"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .drawerContainer
    }
}

public enum PurahThemeChromeOverrideMode: String, Codable, Sendable, CaseIterable, Equatable {
    case augment = "augment"
    case replaceStroke = "replaceStroke"
    case replaceAll = "replaceAll"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .augment
    }
}

public struct PurahThemeRendererBinding: Codable, Sendable, Equatable {
    public static let sheikahRuneRendererId = "purah.sheikah-runes"

    public var rendererId: String
    public var chromeModes: [String: PurahThemeChromeOverrideMode]
    public var params: [String: String]

    public init(
        rendererId: String,
        chromeModes: [String: PurahThemeChromeOverrideMode] = [:],
        params: [String: String] = [:]
    ) {
        self.rendererId = rendererId
        self.chromeModes = chromeModes
        self.params = params
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rendererId = try container.decodeIfPresent(String.self, forKey: .rendererId) ?? ""
        self.chromeModes = try container.decodeIfPresent([String: PurahThemeChromeOverrideMode].self, forKey: .chromeModes) ?? [:]
        self.params = try container.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
    }

    public func chromeMode(for slot: PurahThemeSurfaceSlot) -> PurahThemeChromeOverrideMode {
        chromeModes[slot.rawValue] ?? .augment
    }
}

// MARK: - Shadow & Stroke Primitives

public enum PurahShadowColorRole: String, Codable, Sendable, CaseIterable, Equatable {
    case ambientDark = "ambientDark"
    case specularLight = "specularLight"
    case primaryInk = "primaryInk"
    case accent = "accent"
    case customHex = "customHex"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .ambientDark
    }
}

public struct PurahShadowLayerSpec: Codable, Sendable, Equatable {
    public var colorRole: PurahShadowColorRole
    public var customHex: String?
    public var opacity: Double
    public var radius: CGFloat
    public var x: CGFloat
    public var y: CGFloat

    public init(
        colorRole: PurahShadowColorRole = .ambientDark,
        customHex: String? = nil,
        opacity: Double = 0.25,
        radius: CGFloat = 4.0,
        x: CGFloat = 0.0,
        y: CGFloat = 1.5
    ) {
        self.colorRole = colorRole
        self.customHex = customHex
        self.opacity = Self.clampUnit(opacity)
        self.radius = radius.isFinite ? max(0, radius) : 0
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            colorRole: try container.decodeIfPresent(PurahShadowColorRole.self, forKey: .colorRole) ?? .ambientDark,
            customHex: try container.decodeIfPresent(String.self, forKey: .customHex),
            opacity: try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.25,
            radius: try container.decodeIfPresent(CGFloat.self, forKey: .radius) ?? 4.0,
            x: try container.decodeIfPresent(CGFloat.self, forKey: .x) ?? 0.0,
            y: try container.decodeIfPresent(CGFloat.self, forKey: .y) ?? 1.5
        )
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0.0), 1.0)
    }
}

public enum PurahStrokeGradientMode: String, Codable, Sendable, CaseIterable, Equatable {
    case uniform = "uniform"
    case topDownSpecular = "topDownSpecular"
    case diagonalPillow = "diagonalPillow"
    case topBottomContact = "topBottomContact"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .uniform
    }
}

public enum PurahStrokeColorRole: String, Codable, Sendable, CaseIterable, Equatable {
    case border = "border"
    case specularWhite = "specularWhite"
    case primaryInk = "primaryInk"
    case accent = "accent"
    case customHex = "customHex"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .border
    }
}

public struct PurahStrokePassSpec: Codable, Sendable, Equatable {
    public var colorRole: PurahStrokeColorRole
    public var customHex: String?
    public var width: CGFloat
    public var inset: CGFloat
    public var gradientMode: PurahStrokeGradientMode
    public var primaryOpacity: Double
    public var secondaryOpacity: Double
    public var dashPattern: [CGFloat]

    public init(
        colorRole: PurahStrokeColorRole = .border,
        customHex: String? = nil,
        width: CGFloat = 1.0,
        inset: CGFloat = 0.0,
        gradientMode: PurahStrokeGradientMode = .uniform,
        primaryOpacity: Double = 1.0,
        secondaryOpacity: Double = 1.0,
        dashPattern: [CGFloat] = []
    ) {
        self.colorRole = colorRole
        self.customHex = customHex
        self.width = width.isFinite ? max(0, width) : 0
        self.inset = inset.isFinite ? inset : 0
        self.gradientMode = gradientMode
        self.primaryOpacity = Self.clampUnit(primaryOpacity)
        self.secondaryOpacity = Self.clampUnit(secondaryOpacity)
        self.dashPattern = dashPattern.filter { $0.isFinite && $0 > 0 }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            colorRole: try container.decodeIfPresent(PurahStrokeColorRole.self, forKey: .colorRole) ?? .border,
            customHex: try container.decodeIfPresent(String.self, forKey: .customHex),
            width: try container.decodeIfPresent(CGFloat.self, forKey: .width) ?? 1.0,
            inset: try container.decodeIfPresent(CGFloat.self, forKey: .inset) ?? 0.0,
            gradientMode: try container.decodeIfPresent(PurahStrokeGradientMode.self, forKey: .gradientMode) ?? .uniform,
            primaryOpacity: try container.decodeIfPresent(Double.self, forKey: .primaryOpacity) ?? 1.0,
            secondaryOpacity: try container.decodeIfPresent(Double.self, forKey: .secondaryOpacity) ?? 1.0,
            dashPattern: try container.decodeIfPresent([CGFloat].self, forKey: .dashPattern) ?? []
        )
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0.0), 1.0)
    }
}

// MARK: - Kinematics, Texture, Well Fill & Rail Finish Primitives

public struct PurahPressKinematicsSpec: Codable, Sendable, Equatable {
    public var hoverScale: CGFloat
    public var pressScale: CGFloat
    public var pressOffsetX: CGFloat
    public var pressOffsetY: CGFloat
    public var hoverBorderBoost: Double

    public static let `default` = PurahPressKinematicsSpec()

    public init(
        hoverScale: CGFloat = 1.0,
        pressScale: CGFloat = 0.965,
        pressOffsetX: CGFloat = 0.0,
        pressOffsetY: CGFloat = 0.6,
        hoverBorderBoost: Double = 0.32
    ) {
        self.hoverScale = hoverScale.isFinite ? min(max(hoverScale, 0.90), 1.15) : 1.0
        self.pressScale = pressScale.isFinite ? min(max(pressScale, 0.85), 1.05) : 0.965
        self.pressOffsetX = pressOffsetX.isFinite ? min(max(pressOffsetX, -6.0), 6.0) : 0.0
        self.pressOffsetY = pressOffsetY.isFinite ? min(max(pressOffsetY, -6.0), 6.0) : 0.6
        self.hoverBorderBoost = hoverBorderBoost.isFinite ? min(max(hoverBorderBoost, 0.0), 1.0) : 0.32
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            hoverScale: try container.decodeIfPresent(CGFloat.self, forKey: .hoverScale) ?? 1.0,
            pressScale: try container.decodeIfPresent(CGFloat.self, forKey: .pressScale) ?? 0.965,
            pressOffsetX: try container.decodeIfPresent(CGFloat.self, forKey: .pressOffsetX) ?? 0.0,
            pressOffsetY: try container.decodeIfPresent(CGFloat.self, forKey: .pressOffsetY) ?? 0.6,
            hoverBorderBoost: try container.decodeIfPresent(Double.self, forKey: .hoverBorderBoost) ?? 0.32
        )
    }
}

public enum PurahGrainBlendMode: String, Codable, Sendable, CaseIterable, Equatable {
    case overlay = "overlay"
    case softLight = "softLight"
    case multiply = "multiply"
    case screen = "screen"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .overlay
    }
}

public enum PurahNoiseGeneratorKind: String, Codable, Sendable, CaseIterable, Equatable {
    case none = "none"
    case uniformGaussian = "uniformGaussian"
    case anisotropicLinear = "anisotropicLinear"
    case organicFiber = "organicFiber"
    case cellularEtch = "cellularEtch"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
    }

    public static func fromLegacyGrainKind(_ kind: PurahThemeGrainKind) -> PurahNoiseGeneratorKind {
        switch kind {
        case .none: return .none
        case .anodizedMetal: return .anisotropicLinear
        case .cottonPaper: return .organicFiber
        case .etchedSlate: return .cellularEtch
        case .ceramicMatte: return .uniformGaussian
        }
    }
}

public struct PurahSurfaceTextureSpec: Codable, Sendable, Equatable {
    public var generator: PurahNoiseGeneratorKind
    public var assetRelativePath: String?
    public var intensity: Double
    public var scale: Double
    public var blendMode: PurahGrainBlendMode

    public static let none = PurahSurfaceTextureSpec()

    public init(
        generator: PurahNoiseGeneratorKind = .none,
        assetRelativePath: String? = nil,
        intensity: Double = 0.0,
        scale: Double = 1.0,
        blendMode: PurahGrainBlendMode = .overlay
    ) {
        self.generator = generator
        self.assetRelativePath = assetRelativePath
        self.intensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 0.0
        self.scale = scale.isFinite ? min(max(scale, 0.5), 2.0) : 1.0
        self.blendMode = blendMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            generator: try container.decodeIfPresent(PurahNoiseGeneratorKind.self, forKey: .generator) ?? .none,
            assetRelativePath: try container.decodeIfPresent(String.self, forKey: .assetRelativePath),
            intensity: try container.decodeIfPresent(Double.self, forKey: .intensity) ?? 0.0,
            scale: try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1.0,
            blendMode: try container.decodeIfPresent(PurahGrainBlendMode.self, forKey: .blendMode) ?? .overlay
        )
    }
}

public struct PurahRailBarFinishSpec: Codable, Sendable, Equatable {
    public var leadingHighlightOpacity: Double
    public var trailingShadowOpacity: Double
    public var centerCreaseOpacity: Double
    public var tickInterval: CGFloat
    public var tickOpacity: Double
    public var innerPillowHighlightOpacity: Double

    public static let `default` = PurahRailBarFinishSpec()

    public init(
        leadingHighlightOpacity: Double = 0.45,
        trailingShadowOpacity: Double = 0.14,
        centerCreaseOpacity: Double = 0.0,
        tickInterval: CGFloat = 0.0,
        tickOpacity: Double = 0.0,
        innerPillowHighlightOpacity: Double = 0.38
    ) {
        self.leadingHighlightOpacity = Self.clampUnit(leadingHighlightOpacity)
        self.trailingShadowOpacity = Self.clampUnit(trailingShadowOpacity)
        self.centerCreaseOpacity = Self.clampUnit(centerCreaseOpacity)
        self.tickInterval = tickInterval.isFinite ? max(0, tickInterval) : 0
        self.tickOpacity = Self.clampUnit(tickOpacity)
        self.innerPillowHighlightOpacity = Self.clampUnit(innerPillowHighlightOpacity)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            leadingHighlightOpacity: try container.decodeIfPresent(Double.self, forKey: .leadingHighlightOpacity) ?? 0.45,
            trailingShadowOpacity: try container.decodeIfPresent(Double.self, forKey: .trailingShadowOpacity) ?? 0.14,
            centerCreaseOpacity: try container.decodeIfPresent(Double.self, forKey: .centerCreaseOpacity) ?? 0.0,
            tickInterval: try container.decodeIfPresent(CGFloat.self, forKey: .tickInterval) ?? 0.0,
            tickOpacity: try container.decodeIfPresent(Double.self, forKey: .tickOpacity) ?? 0.0,
            innerPillowHighlightOpacity: try container.decodeIfPresent(Double.self, forKey: .innerPillowHighlightOpacity) ?? 0.38
        )
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0.0), 1.0)
    }
}

public enum PurahRecessedFillStyle: String, Codable, Sendable, CaseIterable, Equatable {
    case darkenedCutout = "darkenedCutout"
    case tintedSameSurface = "tintedSameSurface"

    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .darkenedCutout
    }
}

// MARK: - Unified Orthogonal Surface Spec

/// Style-agnostic, orthogonal surface specification consumed by PurahUI components.
/// Both explicit v3 theme specs and legacy v1/v2 `(materialPreset, borderStyle, physics)`
/// packs compile down to this single representation so UI primitives never branch on
/// named theme styles.
public struct PurahThemeSurfaceSpec: Codable, Sendable, Equatable {
    public var backdropMode: PurahThemeBackdropMode
    public var topLightSheenStrength: Double
    public var sheenSpecularCrispness: Double
    public var recessedFillStyle: PurahRecessedFillStyle
    public var hudPillElevated: Bool
    public var texture: PurahSurfaceTextureSpec
    public var drawerOuterShadows: [PurahShadowLayerSpec]
    public var drawerStrokes: [PurahStrokePassSpec]
    public var cardOuterShadows: [PurahShadowLayerSpec]
    public var cardInnerShadows: [PurahShadowLayerSpec]
    public var cardStrokes: [PurahStrokePassSpec]
    public var wellOuterShadows: [PurahShadowLayerSpec]
    public var wellInnerShadows: [PurahShadowLayerSpec]
    public var wellStrokes: [PurahStrokePassSpec]
    public var buttonOuterShadows: [PurahShadowLayerSpec]
    public var buttonStrokes: [PurahStrokePassSpec]
    public var kinematics: PurahPressKinematicsSpec
    public var railBar: PurahRailBarFinishSpec
    public var renderer: PurahThemeRendererBinding?

    public init(
        backdropMode: PurahThemeBackdropMode = .hudGlass,
        topLightSheenStrength: Double = 0.42,
        sheenSpecularCrispness: Double = 0.42,
        recessedFillStyle: PurahRecessedFillStyle = .darkenedCutout,
        hudPillElevated: Bool = false,
        texture: PurahSurfaceTextureSpec = .none,
        drawerOuterShadows: [PurahShadowLayerSpec] = [],
        drawerStrokes: [PurahStrokePassSpec] = [],
        cardOuterShadows: [PurahShadowLayerSpec] = [],
        cardInnerShadows: [PurahShadowLayerSpec] = [],
        cardStrokes: [PurahStrokePassSpec] = [],
        wellOuterShadows: [PurahShadowLayerSpec] = [],
        wellInnerShadows: [PurahShadowLayerSpec] = [],
        wellStrokes: [PurahStrokePassSpec] = [],
        buttonOuterShadows: [PurahShadowLayerSpec] = [],
        buttonStrokes: [PurahStrokePassSpec] = [],
        kinematics: PurahPressKinematicsSpec = .default,
        railBar: PurahRailBarFinishSpec = .default,
        renderer: PurahThemeRendererBinding? = nil
    ) {
        self.backdropMode = backdropMode
        self.topLightSheenStrength = Self.clampUnit(topLightSheenStrength)
        self.sheenSpecularCrispness = Self.clampUnit(sheenSpecularCrispness)
        self.recessedFillStyle = recessedFillStyle
        self.hudPillElevated = hudPillElevated
        self.texture = texture
        self.drawerOuterShadows = drawerOuterShadows
        self.drawerStrokes = drawerStrokes
        self.cardOuterShadows = cardOuterShadows
        self.cardInnerShadows = cardInnerShadows
        self.cardStrokes = cardStrokes
        self.wellOuterShadows = wellOuterShadows
        self.wellInnerShadows = wellInnerShadows
        self.wellStrokes = wellStrokes
        self.buttonOuterShadows = buttonOuterShadows
        self.buttonStrokes = buttonStrokes
        self.kinematics = kinematics
        self.railBar = railBar
        self.renderer = renderer
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            backdropMode: try container.decodeIfPresent(PurahThemeBackdropMode.self, forKey: .backdropMode) ?? .hudGlass,
            topLightSheenStrength: try container.decodeIfPresent(Double.self, forKey: .topLightSheenStrength) ?? 0.42,
            sheenSpecularCrispness: try container.decodeIfPresent(Double.self, forKey: .sheenSpecularCrispness) ?? 0.42,
            recessedFillStyle: try container.decodeIfPresent(PurahRecessedFillStyle.self, forKey: .recessedFillStyle) ?? .darkenedCutout,
            hudPillElevated: try container.decodeIfPresent(Bool.self, forKey: .hudPillElevated) ?? false,
            texture: try container.decodeIfPresent(PurahSurfaceTextureSpec.self, forKey: .texture) ?? .none,
            drawerOuterShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .drawerOuterShadows) ?? [],
            drawerStrokes: try container.decodeIfPresent([PurahStrokePassSpec].self, forKey: .drawerStrokes) ?? [],
            cardOuterShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .cardOuterShadows) ?? [],
            cardInnerShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .cardInnerShadows) ?? [],
            cardStrokes: try container.decodeIfPresent([PurahStrokePassSpec].self, forKey: .cardStrokes) ?? [],
            wellOuterShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .wellOuterShadows) ?? [],
            wellInnerShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .wellInnerShadows) ?? [],
            wellStrokes: try container.decodeIfPresent([PurahStrokePassSpec].self, forKey: .wellStrokes) ?? [],
            buttonOuterShadows: try container.decodeIfPresent([PurahShadowLayerSpec].self, forKey: .buttonOuterShadows) ?? [],
            buttonStrokes: try container.decodeIfPresent([PurahStrokePassSpec].self, forKey: .buttonStrokes) ?? [],
            kinematics: try container.decodeIfPresent(PurahPressKinematicsSpec.self, forKey: .kinematics) ?? .default,
            railBar: try container.decodeIfPresent(PurahRailBarFinishSpec.self, forKey: .railBar) ?? .default,
            renderer: try container.decodeIfPresent(PurahThemeRendererBinding.self, forKey: .renderer)
        )
    }

    /// Collects any explicit custom hex colors declared inside shadow or stroke layers for validation.
    public var customHexColors: [String] {
        let shadowHexes = (drawerOuterShadows + cardOuterShadows + cardInnerShadows + wellOuterShadows + wellInnerShadows + buttonOuterShadows)
            .compactMap(\.customHex)
        let strokeHexes = (drawerStrokes + cardStrokes + wellStrokes + buttonStrokes)
            .compactMap(\.customHex)
        return shadowHexes + strokeHexes
    }

    // MARK: - Deterministic Legacy Synthesis (v1 / v2 -> SurfaceSpec)

    public static func synthesized(
        materialPreset: PurahThemeMaterialPreset,
        borderStyle: PurahThemeBorderStyle,
        geometry: PurahThemeGeometry,
        physics: PurahThemeSurfacePhysics
    ) -> PurahThemeSurfaceSpec {
        let isPillowExtruded = (borderStyle == .neumorphicExtruded || materialPreset == .neumorphicSoft)
        let bw = CGFloat(geometry.borderWidth)
        let specStrength = physics.elevatedSpecularStrength
        let bottomStrength = physics.elevatedBottomShadowStrength
        let recessedStrength = physics.recessedInnerShadowStrength

        let noiseKind = PurahNoiseGeneratorKind.fromLegacyGrainKind(physics.grainKind)
        let blendMode: PurahGrainBlendMode = switch physics.grainKind {
        case .cottonPaper: .multiply
        case .ceramicMatte: .softLight
        case .none, .anodizedMetal, .etchedSlate: .overlay
        }
        let texture = PurahSurfaceTextureSpec(
            generator: noiseKind,
            assetRelativePath: nil,
            intensity: physics.grainIntensity,
            scale: physics.grainScale,
            blendMode: blendMode
        )

        let crispness: Double = switch physics.grainKind {
        case .anodizedMetal: 0.86
        case .etchedSlate: 0.58
        case .cottonPaper: 0.35
        case .ceramicMatte: 0.30
        case .none: 0.42
        }

        let railBar: PurahRailBarFinishSpec = switch physics.railFinish {
        case .glassSheath:
            PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.45,
                trailingShadowOpacity: 0.14,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.38
            )
        case .machinedMetal:
            PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.28,
                trailingShadowOpacity: 0.24,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.26
            )
        case .etchedRunes:
            PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.16,
                trailingShadowOpacity: 0.16,
                centerCreaseOpacity: 0.44,
                tickInterval: 14,
                tickOpacity: 0.32,
                innerPillowHighlightOpacity: 0.12
            )
        case .paperBookmark:
            PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.42,
                trailingShadowOpacity: 0.18,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.08
            )
        case .moldedSilicone:
            PurahRailBarFinishSpec(
                leadingHighlightOpacity: 0.36,
                trailingShadowOpacity: 0.28,
                centerCreaseOpacity: 0.0,
                tickInterval: 0,
                tickOpacity: 0.0,
                innerPillowHighlightOpacity: 0.40
            )
        }

        let drawerOuterShadows: [PurahShadowLayerSpec] = [
            PurahShadowLayerSpec(
                colorRole: .ambientDark,
                opacity: clampUnit(0.24 + 0.18 * bottomStrength),
                radius: materialPreset == .frostedTonal ? 16 : (materialPreset == .mattePaper ? 20 : 28),
                x: 0,
                y: 5
            ),
            PurahShadowLayerSpec(
                colorRole: .ambientDark,
                opacity: clampUnit(0.16 + 0.32 * bottomStrength),
                radius: 3,
                x: 0,
                y: 1
            )
        ]

        let drawerStrokes: [PurahStrokePassSpec]
        let cardOuterShadows: [PurahShadowLayerSpec]
        let cardInnerShadows: [PurahShadowLayerSpec]
        let cardStrokes: [PurahStrokePassSpec]
        let wellInnerShadows: [PurahShadowLayerSpec]
        let wellStrokes: [PurahStrokePassSpec]
        let buttonOuterShadows: [PurahShadowLayerSpec]
        let buttonStrokes: [PurahStrokePassSpec]

        if isPillowExtruded {
            drawerStrokes = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: max(0.65, bw),
                    inset: 0.0,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: clampUnit(0.90 * specStrength),
                    secondaryOpacity: clampUnit(0.72 * bottomStrength)
                )
            ]
            cardOuterShadows = [
                PurahShadowLayerSpec(
                    colorRole: .specularLight,
                    opacity: clampUnit(0.54 * specStrength),
                    radius: 1.5,
                    x: -0.9,
                    y: -0.9
                ),
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.54 * bottomStrength),
                    radius: 1.8,
                    x: 1.1,
                    y: 1.4
                )
            ]
            cardInnerShadows = [
                PurahShadowLayerSpec(
                    colorRole: .specularLight,
                    opacity: clampUnit(0.68 * specStrength),
                    radius: 7.0,
                    x: 1.0,
                    y: 1.0
                ),
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.52 * bottomStrength),
                    radius: 7.0,
                    x: -1.0,
                    y: -1.0
                )
            ]
            cardStrokes = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: max(0.6, bw),
                    inset: 0.0,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: clampUnit(0.80 * specStrength),
                    secondaryOpacity: clampUnit(0.64 * bottomStrength)
                )
            ]
            wellInnerShadows = [
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.75 * recessedStrength),
                    radius: 3.5,
                    x: 1.5,
                    y: 1.5
                ),
                PurahShadowLayerSpec(
                    colorRole: .specularLight,
                    opacity: clampUnit(0.72 * recessedStrength),
                    radius: 3.0,
                    x: -1.2,
                    y: -1.2
                )
            ]
            wellStrokes = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.8,
                    inset: 0.4,
                    gradientMode: .diagonalPillow,
                    primaryOpacity: clampUnit(0.62 * recessedStrength),
                    secondaryOpacity: clampUnit(0.80 * recessedStrength)
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: max(0.6, bw),
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.75,
                    secondaryOpacity: 0.75
                )
            ]
            buttonOuterShadows = cardOuterShadows
            buttonStrokes = cardStrokes
        } else {
            let bottomContactOpacity = clampUnit(0.18 + 0.42 * bottomStrength)
            let specularInset: CGFloat = borderStyle == .refractiveDoubleRim ? 0.75 : (borderStyle == .bevelTactile ? 0.6 : 0.5)
            let cardBorderOpacity: Double = (borderStyle == .razorHairline || borderStyle == .runeAccent) ? 1.0 : 0.72
            let contactInset: CGFloat = borderStyle == .bevelTactile ? -0.35 : (borderStyle == .razorHairline ? 0.4 : 0.0)

            var synthesizedDrawerStrokes: [PurahStrokePassSpec] = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: borderStyle == .razorHairline ? 1.0 : 0.95,
                    inset: specularInset,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: specStrength,
                    secondaryOpacity: borderStyle == .refractiveDoubleRim ? 0.08 : 0.0
                )
            ]
            if borderStyle != .refractiveDoubleRim {
                synthesizedDrawerStrokes.append(
                    PurahStrokePassSpec(
                        colorRole: .primaryInk,
                        width: 1.0,
                        inset: borderStyle == .razorHairline ? 0.4 : 0.0,
                        gradientMode: .topBottomContact,
                        primaryOpacity: 0.0,
                        secondaryOpacity: bottomContactOpacity
                    )
                )
            }
            synthesizedDrawerStrokes.append(
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: bw,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            )
            drawerStrokes = synthesizedDrawerStrokes

            cardOuterShadows = [
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.14 + 0.30 * bottomStrength),
                    radius: materialPreset == .mattePaper ? 3.0 : 2.5,
                    x: 0,
                    y: 1.2
                )
            ]
            cardInnerShadows = []
            cardStrokes = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: borderStyle == .razorHairline ? 1.0 : 0.9,
                    inset: 0.5,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: specStrength,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .primaryInk,
                    width: borderStyle == .refractiveDoubleRim ? 0.85 : 1.0,
                    inset: contactInset,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: bottomContactOpacity
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: bw,
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: cardBorderOpacity,
                    secondaryOpacity: cardBorderOpacity
                )
            ]

            wellInnerShadows = [
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.54 * recessedStrength),
                    radius: 3.2,
                    x: 0,
                    y: 1.6
                )
            ]

            var synthesizedWellStrokes: [PurahStrokePassSpec] = []
            if borderStyle == .runeAccent {
                synthesizedWellStrokes.append(
                    PurahStrokePassSpec(
                        colorRole: .accent,
                        width: 0.95,
                        inset: 1.1,
                        gradientMode: .uniform,
                        primaryOpacity: 0.28,
                        secondaryOpacity: 0.28
                    )
                )
            }
            synthesizedWellStrokes.append(
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: .topBottomContact,
                    primaryOpacity: 0.0,
                    secondaryOpacity: clampUnit(0.72 * recessedStrength)
                )
            )
            synthesizedWellStrokes.append(
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: max(0.75, bw),
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: 0.88,
                    secondaryOpacity: 0.88
                )
            )
            wellStrokes = synthesizedWellStrokes

            buttonOuterShadows = [
                PurahShadowLayerSpec(
                    colorRole: .ambientDark,
                    opacity: clampUnit(0.14 + 0.30 * bottomStrength),
                    radius: 1.6,
                    x: 0,
                    y: 1.0
                )
            ]
            buttonStrokes = [
                PurahStrokePassSpec(
                    colorRole: .specularWhite,
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: .topDownSpecular,
                    primaryOpacity: specStrength,
                    secondaryOpacity: 0.0
                ),
                PurahStrokePassSpec(
                    colorRole: .border,
                    width: min(1.0, max(0.75, bw)),
                    inset: 0.0,
                    gradientMode: .uniform,
                    primaryOpacity: cardBorderOpacity,
                    secondaryOpacity: cardBorderOpacity
                )
            ]
        }

        let renderer: PurahThemeRendererBinding? = borderStyle == .runeAccent
            ? PurahThemeRendererBinding(
                rendererId: PurahThemeRendererBinding.sheikahRuneRendererId,
                chromeModes: [
                    PurahThemeSurfaceSlot.drawerContainer.rawValue: .augment,
                    PurahThemeSurfaceSlot.recessedWell.rawValue: .augment,
                    PurahThemeSurfaceSlot.railBar.rawValue: .augment
                ],
                params: [:]
            )
            : nil

        return PurahThemeSurfaceSpec(
            backdropMode: physics.backdropMode,
            topLightSheenStrength: physics.topLightSheenStrength,
            sheenSpecularCrispness: crispness,
            recessedFillStyle: isPillowExtruded ? .tintedSameSurface : .darkenedCutout,
            hudPillElevated: materialPreset == .liquidGlass,
            texture: texture,
            drawerOuterShadows: drawerOuterShadows,
            drawerStrokes: drawerStrokes,
            cardOuterShadows: cardOuterShadows,
            cardInnerShadows: cardInnerShadows,
            cardStrokes: cardStrokes,
            wellOuterShadows: [],
            wellInnerShadows: wellInnerShadows,
            wellStrokes: wellStrokes,
            buttonOuterShadows: buttonOuterShadows,
            buttonStrokes: buttonStrokes,
            kinematics: .default,
            railBar: railBar,
            renderer: renderer
        )
    }

    // MARK: - User Override Application (Tactility Editor)

    public func applying(
        override: PurahThemeUserOverride,
        basePhysics: PurahThemeSurfacePhysics,
        baseBorderWidth: Double
    ) -> PurahThemeSurfaceSpec {
        guard !override.isEmpty else { return self }
        var spec = self

        for (key, rawValue) in override.values {
            guard rawValue.isFinite else { continue }
            switch key {
            case .grainIntensity:
                let clamped = Self.clampUnit(rawValue)
                spec.texture.intensity = clamped
                if clamped > 0.001 && spec.texture.generator == .none && spec.texture.assetRelativePath == nil {
                    spec.texture.generator = .anisotropicLinear
                }

            case .topLightSheenStrength:
                spec.topLightSheenStrength = Self.clampUnit(rawValue)

            case .elevatedSpecularStrength:
                let target = Self.clampUnit(rawValue)
                let baseRef = basePhysics.elevatedSpecularStrength > 0.01 ? basePhysics.elevatedSpecularStrength : 0.72
                let factor = target / baseRef
                spec.drawerStrokes = Self.scaleSpecularStrokes(spec.drawerStrokes, factor: factor, fallbackTarget: target)
                spec.cardStrokes = Self.scaleSpecularStrokes(spec.cardStrokes, factor: factor, fallbackTarget: target)
                spec.buttonStrokes = Self.scaleSpecularStrokes(spec.buttonStrokes, factor: factor, fallbackTarget: target)
                spec.cardOuterShadows = Self.scaleShadows(spec.cardOuterShadows, role: .specularLight, factor: factor)
                spec.cardInnerShadows = Self.scaleShadows(spec.cardInnerShadows, role: .specularLight, factor: factor)
                spec.buttonOuterShadows = Self.scaleShadows(spec.buttonOuterShadows, role: .specularLight, factor: factor)

            case .recessedInnerShadowStrength:
                let target = Self.clampUnit(rawValue)
                let baseRef = basePhysics.recessedInnerShadowStrength > 0.01 ? basePhysics.recessedInnerShadowStrength : 0.50
                let factor = target / baseRef
                spec.wellInnerShadows = spec.wellInnerShadows.map { layer in
                    var copy = layer
                    copy.opacity = Self.clampUnit(layer.opacity * factor)
                    return copy
                }
                spec.wellStrokes = spec.wellStrokes.map { stroke in
                    guard stroke.gradientMode == .topBottomContact
                        || stroke.gradientMode == .diagonalPillow
                        || stroke.colorRole == .specularWhite else {
                        return stroke
                    }
                    var copy = stroke
                    copy.primaryOpacity = Self.clampUnit(stroke.primaryOpacity * factor)
                    copy.secondaryOpacity = Self.clampUnit(stroke.secondaryOpacity * factor)
                    return copy
                }

            case .borderWidth:
                let clampedWidth = min(max(rawValue, 0.4), 2.5)
                let baseRef = baseBorderWidth > 0.01 ? baseBorderWidth : 0.8
                let ratio = CGFloat(clampedWidth / baseRef)
                spec.drawerStrokes = Self.scaleBorderStrokeWidths(spec.drawerStrokes, ratio: ratio)
                spec.cardStrokes = Self.scaleBorderStrokeWidths(spec.cardStrokes, ratio: ratio)
                spec.wellStrokes = Self.scaleBorderStrokeWidths(spec.wellStrokes, ratio: ratio)
                spec.buttonStrokes = Self.scaleBorderStrokeWidths(spec.buttonStrokes, ratio: ratio)

            case .drawerFillOpacity, .auroraStrength, .glowStrength:
                break
            }
        }
        return spec
    }

    private static func scaleSpecularStrokes(
        _ strokes: [PurahStrokePassSpec],
        factor: Double,
        fallbackTarget: Double
    ) -> [PurahStrokePassSpec] {
        strokes.map { stroke in
            var copy = stroke
            switch stroke.gradientMode {
            case .topDownSpecular:
                let scaled = stroke.primaryOpacity > 0.001 ? stroke.primaryOpacity * factor : fallbackTarget
                copy.primaryOpacity = clampUnit(scaled)
                copy.secondaryOpacity = clampUnit(stroke.secondaryOpacity * factor)
            case .diagonalPillow:
                let scaled = stroke.primaryOpacity > 0.001 ? stroke.primaryOpacity * factor : fallbackTarget
                copy.primaryOpacity = clampUnit(scaled)
            case .uniform, .topBottomContact:
                if stroke.colorRole == .specularWhite {
                    let scaled = stroke.primaryOpacity > 0.001 ? stroke.primaryOpacity * factor : fallbackTarget
                    copy.primaryOpacity = clampUnit(scaled)
                }
            }
            return copy
        }
    }

    private static func scaleShadows(
        _ shadows: [PurahShadowLayerSpec],
        role: PurahShadowColorRole,
        factor: Double
    ) -> [PurahShadowLayerSpec] {
        shadows.map { layer in
            guard layer.colorRole == role else { return layer }
            var copy = layer
            copy.opacity = clampUnit(layer.opacity * factor)
            return copy
        }
    }

    private static func scaleBorderStrokeWidths(
        _ strokes: [PurahStrokePassSpec],
        ratio: CGFloat
    ) -> [PurahStrokePassSpec] {
        strokes.map { stroke in
            let isPrimaryPerimeter = (stroke.inset == 0.0)
                && (stroke.colorRole == .border
                    || stroke.colorRole == .primaryInk
                    || stroke.gradientMode == .diagonalPillow)
            guard isPrimaryPerimeter else { return stroke }
            var copy = stroke
            copy.width = min(max(stroke.width * ratio, 0.4), 3.0)
            return copy
        }
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0.0), 1.0)
    }
}
