// Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift
import SwiftUI
import AppKit
import Foundation

// MARK: - SDK Version & ABI Generation

/// Semantic version of the zero-dependency Purah Plugin Swift SDK.
public enum PurahSDKVersion {
    public static let current = "1.1.0"
}

/// The ABI generation this SDK is written against.
///
/// Export it from `purahPluginABIVersion`. The host accepts every generation
/// in `PurahPluginABI.supportedMajorVersions`, so an old plugin keeps loading
/// while a new one can rely on `context.capabilities` instead of guessing.
public enum PurahExternalPluginABI {
    public static let current = "1"

    /// Capability names the v1 SDK knows about. The authoritative list is the
    /// host's `context.capabilities`; this is only the compile-time vocabulary.
    public static let capabilities: [String] = [
        "context.live",
        "context.themeTokens",
        "context.grantedPermissions",
        "drawer.composite",
        "drawer.stepped",
        "drawer.overview",
        "header.accessory",
        "header.trailing",
        "settings.schema",
        "rail.state",
        "rail.dynamicColor",
        "rail.activity",
        "rail.refresh",
        "polling.hostTimer",
        "ai.ask",
        "ai.context",
        "ai.actions",
        "alerts.edge",
        "alerts.pod",
        "contextMenu.custom",
        "handoff.receive",
        "handoff.send"
    ]

    public static func abiVersion() -> UnsafePointer<CChar> {
        PurahCStringPool.internStatic(current)
    }

    /// `true` when the host advertised a capability. Use this instead of
    /// comparing `hostABIVersion`, because a capability may be added without
    /// moving the generation.
    public static func host(_ context: PurahExternalContext?, supports capability: String) -> Bool {
        context?.capabilities.contains(capability) ?? false
    }
}

// MARK: - C-ABI String Lifetime Pool

/// Keeps ABI strings alive until either the process exits (stable metadata) or
/// the host has consumed one of the next 64 dynamic JSON responses.
public enum PurahCStringPool {
    private static let lock = NSLock()
    nonisolated(unsafe) private static let emptyCString: UnsafePointer<CChar> = {
        let ptr = UnsafeMutablePointer<CChar>.allocate(capacity: 1)
        ptr.initialize(to: 0)
        return UnsafePointer(ptr)
    }()
    nonisolated(unsafe) private static var interned: [String: UnsafeMutablePointer<CChar>] = [:]
    nonisolated(unsafe) private static var transient: [UnsafeMutablePointer<CChar>?] = Array(repeating: nil, count: 64)
    nonisolated(unsafe) private static var nextTransientIndex = 0

    public static func internStatic(_ string: String) -> UnsafePointer<CChar> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = interned[string] {
            return UnsafePointer(existing)
        }
        guard let stored = strdup(string) else {
            return emptyCString
        }
        interned[string] = stored
        return UnsafePointer(stored)
    }

    public static func publishTransient(_ string: String) -> UnsafePointer<CChar>? {
        lock.lock()
        defer { lock.unlock() }
        guard let stored = strdup(string) else { return nil }
        let index = nextTransientIndex
        nextTransientIndex = (index + 1) % transient.count
        if let previous = transient[index] {
            free(previous)
        }
        transient[index] = stored
        return UnsafePointer(stored)
    }
}

/// Chooses black or white for text drawn directly on `color`.
///
/// Plugin components cannot assume the host accent is dark. This keeps a
/// selected pill readable in light and dark themes without hardcoding a theme
/// ID or a specific palette.
private func purahContrastInk(on color: Color) -> Color {
    guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return .white }
    let luminance = 0.2126 * rgb.redComponent
        + 0.7152 * rgb.greenComponent
        + 0.0722 * rgb.blueComponent
    return luminance > 0.62 ? .black : .white
}

// MARK: - Context Payload

public struct PurahExternalShadowLayerSpec: Codable, Equatable, Sendable {
    public let colorRole: String
    public let customHex: String?
    public let opacity: Double
    public let radius: CGFloat
    public let x: CGFloat
    public let y: CGFloat

    public init(
        colorRole: String = "ambientDark",
        customHex: String? = nil,
        opacity: Double = 0.25,
        radius: CGFloat = 4.0,
        x: CGFloat = 0.0,
        y: CGFloat = 1.5
    ) {
        self.colorRole = colorRole
        self.customHex = customHex
        self.opacity = opacity
        self.radius = radius
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.colorRole = try c.decodeIfPresent(String.self, forKey: .colorRole) ?? "ambientDark"
        self.customHex = try c.decodeIfPresent(String.self, forKey: .customHex)
        self.opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 0.25
        self.radius = try c.decodeIfPresent(CGFloat.self, forKey: .radius) ?? 4.0
        self.x = try c.decodeIfPresent(CGFloat.self, forKey: .x) ?? 0.0
        self.y = try c.decodeIfPresent(CGFloat.self, forKey: .y) ?? 1.5
    }
}

public struct PurahExternalStrokePassSpec: Codable, Equatable, Sendable {
    public let colorRole: String
    public let customHex: String?
    public let width: CGFloat
    public let inset: CGFloat
    public let gradientMode: String
    public let primaryOpacity: Double
    public let secondaryOpacity: Double
    public let dashPattern: [CGFloat]

    public init(
        colorRole: String = "border",
        customHex: String? = nil,
        width: CGFloat = 1.0,
        inset: CGFloat = 0.0,
        gradientMode: String = "uniform",
        primaryOpacity: Double = 1.0,
        secondaryOpacity: Double = 1.0,
        dashPattern: [CGFloat] = []
    ) {
        self.colorRole = colorRole
        self.customHex = customHex
        self.width = width
        self.inset = inset
        self.gradientMode = gradientMode
        self.primaryOpacity = primaryOpacity
        self.secondaryOpacity = secondaryOpacity
        self.dashPattern = dashPattern
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.colorRole = try c.decodeIfPresent(String.self, forKey: .colorRole) ?? "border"
        self.customHex = try c.decodeIfPresent(String.self, forKey: .customHex)
        self.width = try c.decodeIfPresent(CGFloat.self, forKey: .width) ?? 1.0
        self.inset = try c.decodeIfPresent(CGFloat.self, forKey: .inset) ?? 0.0
        self.gradientMode = try c.decodeIfPresent(String.self, forKey: .gradientMode) ?? "uniform"
        self.primaryOpacity = try c.decodeIfPresent(Double.self, forKey: .primaryOpacity) ?? 1.0
        self.secondaryOpacity = try c.decodeIfPresent(Double.self, forKey: .secondaryOpacity) ?? 1.0
        self.dashPattern = try c.decodeIfPresent([CGFloat].self, forKey: .dashPattern) ?? []
    }
}

public struct PurahExternalPressKinematicsSpec: Codable, Equatable, Sendable {
    public let hoverScale: CGFloat
    public let pressScale: CGFloat
    public let pressOffsetX: CGFloat
    public let pressOffsetY: CGFloat
    public let hoverBorderBoost: Double

    public static let `default` = PurahExternalPressKinematicsSpec()

    public init(
        hoverScale: CGFloat = 1.0,
        pressScale: CGFloat = 0.965,
        pressOffsetX: CGFloat = 0.0,
        pressOffsetY: CGFloat = 0.6,
        hoverBorderBoost: Double = 0.32
    ) {
        self.hoverScale = hoverScale
        self.pressScale = pressScale
        self.pressOffsetX = pressOffsetX
        self.pressOffsetY = pressOffsetY
        self.hoverBorderBoost = hoverBorderBoost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.hoverScale = try c.decodeIfPresent(CGFloat.self, forKey: .hoverScale) ?? 1.0
        self.pressScale = try c.decodeIfPresent(CGFloat.self, forKey: .pressScale) ?? 0.965
        self.pressOffsetX = try c.decodeIfPresent(CGFloat.self, forKey: .pressOffsetX) ?? 0.0
        self.pressOffsetY = try c.decodeIfPresent(CGFloat.self, forKey: .pressOffsetY) ?? 0.6
        self.hoverBorderBoost = try c.decodeIfPresent(Double.self, forKey: .hoverBorderBoost) ?? 0.32
    }
}

public struct PurahExternalSurfaceSpec: Codable, Equatable, Sendable {
    public let recessedFillStyle: String
    public let sheenSpecularCrispness: Double
    public let cardOuterShadows: [PurahExternalShadowLayerSpec]
    public let cardInnerShadows: [PurahExternalShadowLayerSpec]
    public let cardStrokes: [PurahExternalStrokePassSpec]
    public let wellInnerShadows: [PurahExternalShadowLayerSpec]
    public let wellStrokes: [PurahExternalStrokePassSpec]
    public let buttonOuterShadows: [PurahExternalShadowLayerSpec]
    public let buttonStrokes: [PurahExternalStrokePassSpec]
    public let kinematics: PurahExternalPressKinematicsSpec

    public init(
        recessedFillStyle: String = "darkenedCutout",
        sheenSpecularCrispness: Double = 0.42,
        cardOuterShadows: [PurahExternalShadowLayerSpec] = [],
        cardInnerShadows: [PurahExternalShadowLayerSpec] = [],
        cardStrokes: [PurahExternalStrokePassSpec] = [],
        wellInnerShadows: [PurahExternalShadowLayerSpec] = [],
        wellStrokes: [PurahExternalStrokePassSpec] = [],
        buttonOuterShadows: [PurahExternalShadowLayerSpec] = [],
        buttonStrokes: [PurahExternalStrokePassSpec] = [],
        kinematics: PurahExternalPressKinematicsSpec = .default
    ) {
        self.recessedFillStyle = recessedFillStyle
        self.sheenSpecularCrispness = sheenSpecularCrispness
        self.cardOuterShadows = cardOuterShadows
        self.cardInnerShadows = cardInnerShadows
        self.cardStrokes = cardStrokes
        self.wellInnerShadows = wellInnerShadows
        self.wellStrokes = wellStrokes
        self.buttonOuterShadows = buttonOuterShadows
        self.buttonStrokes = buttonStrokes
        self.kinematics = kinematics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.recessedFillStyle = try c.decodeIfPresent(String.self, forKey: .recessedFillStyle) ?? "darkenedCutout"
        self.sheenSpecularCrispness = try c.decodeIfPresent(Double.self, forKey: .sheenSpecularCrispness) ?? 0.42
        self.cardOuterShadows = try c.decodeIfPresent([PurahExternalShadowLayerSpec].self, forKey: .cardOuterShadows) ?? []
        self.cardInnerShadows = try c.decodeIfPresent([PurahExternalShadowLayerSpec].self, forKey: .cardInnerShadows) ?? []
        self.cardStrokes = try c.decodeIfPresent([PurahExternalStrokePassSpec].self, forKey: .cardStrokes) ?? []
        self.wellInnerShadows = try c.decodeIfPresent([PurahExternalShadowLayerSpec].self, forKey: .wellInnerShadows) ?? []
        self.wellStrokes = try c.decodeIfPresent([PurahExternalStrokePassSpec].self, forKey: .wellStrokes) ?? []
        self.buttonOuterShadows = try c.decodeIfPresent([PurahExternalShadowLayerSpec].self, forKey: .buttonOuterShadows) ?? []
        self.buttonStrokes = try c.decodeIfPresent([PurahExternalStrokePassSpec].self, forKey: .buttonStrokes) ?? []
        self.kinematics = try c.decodeIfPresent(PurahExternalPressKinematicsSpec.self, forKey: .kinematics) ?? .default
    }
}

public struct PurahExternalThemeTokens: Codable, Equatable, Sendable {
    public let themeId: String
    public let materialPreset: String
    public let borderStyle: String
    /// `"rounded" | "sans" | "monospaced" | "serif"`
    public let typographyStyle: String
    public let surface0Hex: String
    public let cardFillHex: String
    public let cardFillOpacity: Double
    public let controlFillHex: String
    public let controlFillOpacity: Double
    public let hairlineBorderHex: String
    public let hairlineBorderOpacity: Double
    public let primaryInkHex: String
    public let secondaryInkHex: String
    public let primaryAccentHex: String
    public let warningAccentHex: String
    public let dangerAccentHex: String
    public let successAccentHex: String
    public let cardRadius: Double
    public let controlRadius: Double
    public let borderWidth: Double
    public let displayFontFamily: String?
    public let bodyFontFamily: String?
    public let monoFontFamily: String?
    public let cjkFontFamily: String?
    public let titleTracking: Double
    public let labelTracking: Double
    public let uppercaseSectionLabels: Bool
    // Additive ABI v2 surface physics & tactile tokens
    /// `"hudGlass" | "frostedMaterial" | "opaqueMatte"`
    public let backdropMode: String?
    public let grainKind: String?
    public let grainIntensity: Double?
    public let topLightSheenStrength: Double?
    public let elevatedSpecularStrength: Double?
    public let elevatedBottomShadowStrength: Double?
    public let recessedInnerShadowStrength: Double?
    public let railFinish: String?
    public let specularBorderHex: String?
    public let specularBorderOpacity: Double?
    public let controlElevatedFillHex: String?
    public let controlElevatedFillOpacity: Double?
    // Additive ABI v3 orthogonal parametric surface spec
    public let surfaceSpec: PurahExternalSurfaceSpec?

    /// Returns the host-supplied parametric `surfaceSpec` or synthesizes a clean
    /// style-agnostic fallback when running against an older v1/v2 host.
    public var resolvedSurfaceSpec: PurahExternalSurfaceSpec {
        if let surfaceSpec {
            return surfaceSpec
        }
        let specStrength = resolvedElevatedSpecularStrength
        let bottomStrength = resolvedElevatedBottomShadowStrength
        let recessStrength = resolvedRecessedInnerShadowStrength
        let bw = CGFloat(borderWidth)
        return PurahExternalSurfaceSpec(
            recessedFillStyle: "darkenedCutout",
            sheenSpecularCrispness: 0.42,
            cardOuterShadows: [
                PurahExternalShadowLayerSpec(
                    colorRole: "ambientDark",
                    opacity: min(1.0, 0.14 + 0.30 * bottomStrength),
                    radius: 2.5,
                    x: 0,
                    y: 1.2
                )
            ],
            cardInnerShadows: [],
            cardStrokes: [
                PurahExternalStrokePassSpec(
                    colorRole: "specularWhite",
                    width: 0.9,
                    inset: 0.5,
                    gradientMode: "topDownSpecular",
                    primaryOpacity: specStrength,
                    secondaryOpacity: 0.0
                ),
                PurahExternalStrokePassSpec(
                    colorRole: "border",
                    width: max(0.5, bw),
                    inset: 0.0,
                    gradientMode: "uniform",
                    primaryOpacity: 1.0,
                    secondaryOpacity: 1.0
                )
            ],
            wellInnerShadows: [
                PurahExternalShadowLayerSpec(
                    colorRole: "ambientDark",
                    opacity: min(1.0, 0.54 * recessStrength),
                    radius: 3.2,
                    x: 0,
                    y: 1.6
                )
            ],
            wellStrokes: [
                PurahExternalStrokePassSpec(
                    colorRole: "specularWhite",
                    width: 1.0,
                    inset: 0.4,
                    gradientMode: "topBottomContact",
                    primaryOpacity: 0.0,
                    secondaryOpacity: min(1.0, 0.72 * recessStrength)
                ),
                PurahExternalStrokePassSpec(
                    colorRole: "border",
                    width: max(0.75, bw),
                    inset: 0.0,
                    gradientMode: "uniform",
                    primaryOpacity: 0.88,
                    secondaryOpacity: 0.88
                )
            ],
            buttonOuterShadows: [
                PurahExternalShadowLayerSpec(
                    colorRole: "ambientDark",
                    opacity: min(1.0, 0.14 + 0.30 * bottomStrength),
                    radius: 1.6,
                    x: 0,
                    y: 1.0
                )
            ],
            buttonStrokes: [
                PurahExternalStrokePassSpec(
                    colorRole: "specularWhite",
                    width: 0.95,
                    inset: 0.4,
                    gradientMode: "topDownSpecular",
                    primaryOpacity: specStrength,
                    secondaryOpacity: 0.0
                ),
                PurahExternalStrokePassSpec(
                    colorRole: "border",
                    width: min(1.0, max(0.75, bw)),
                    inset: 0.0,
                    gradientMode: "uniform",
                    primaryOpacity: 0.85,
                    secondaryOpacity: 0.85
                )
            ],
            kinematics: .default
        )
    }

    public var cardFill: Color { Color(hex: cardFillHex).opacity(cardFillOpacity) }
    public var controlFill: Color { Color(hex: controlFillHex).opacity(controlFillOpacity) }
    public var controlElevatedFill: Color {
        Color(hex: controlElevatedFillHex ?? controlFillHex)
            .opacity(controlElevatedFillOpacity ?? min(1.0, controlFillOpacity * 1.35))
    }
    public var hairlineBorder: Color { Color(hex: hairlineBorderHex).opacity(hairlineBorderOpacity) }
    public var specularBorder: Color {
        Color(hex: specularBorderHex ?? "#FFFFFF")
            .opacity(specularBorderOpacity ?? 0.25)
    }
    public var resolvedTopLightSheenStrength: Double { topLightSheenStrength ?? 0.35 }
    public var resolvedElevatedSpecularStrength: Double { elevatedSpecularStrength ?? 0.45 }
    public var resolvedElevatedBottomShadowStrength: Double { elevatedBottomShadowStrength ?? 0.45 }
    public var resolvedRecessedInnerShadowStrength: Double { recessedInnerShadowStrength ?? 0.45 }
    public var primaryInk: Color { Color(hex: primaryInkHex) }
    public var secondaryInk: Color { Color(hex: secondaryInkHex) }
    public var primaryAccent: Color { Color(hex: primaryAccentHex) }
    public var warningAccent: Color { Color(hex: warningAccentHex) }
    public var dangerAccent: Color { Color(hex: dangerAccentHex) }
    public var successAccent: Color { Color(hex: successAccentHex) }

    public var fontDesign: Font.Design {
        switch typographyStyle {
        case "rounded": return .rounded
        case "monospaced": return .monospaced
        case "serif": return .serif
        default: return .default
        }
    }

    public func displayFont(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        resolvedFont(
            family: displayFontFamily ?? bodyFontFamily,
            size: size,
            weight: weight,
            design: fontDesign
        )
    }

    public func bodyFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        resolvedFont(
            family: bodyFontFamily ?? displayFontFamily,
            size: size,
            weight: weight,
            design: fontDesign
        )
    }

    public func monoFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        resolvedFont(
            family: monoFontFamily,
            size: size,
            weight: weight,
            design: .monospaced
        )
    }

    private func resolvedFont(
        family: String?,
        size: CGFloat,
        weight: Font.Weight,
        design: Font.Design
    ) -> Font {
        if let family, !family.isEmpty, Self.isFontAvailable(family) {
            return .custom(family, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: design)
    }

    private static func isFontAvailable(_ name: String) -> Bool {
        NSFont(name: name, size: 12) != nil
            || NSFont(
                descriptor: NSFontDescriptor(fontAttributes: [.family: name]),
                size: 12
            ) != nil
    }
}

public struct PurahExternalContext: Codable, Sendable {
    public let pluginId: String
    /// The ABI generation of the host that produced this payload.
    public let hostABIVersion: String
    /// Capability names the host actually implements.
    public let capabilities: [String]
    public let edge: String            // "left" or "right"
    public let railWidth: Double
    public let slotHeight: Double
    public let drawerWidth: Double
    public let isExpanded: Bool
    public let isPinned: Bool
    public let isDark: Bool
    public let accentColorHex: String
    public let storageDirectoryPath: String
    /// Sub-item ids the rail is currently showing — a "+N more" overview must
    /// exclude these or it repeats entries the user already sees.
    public let visibleSubItemIds: [String]
    /// Whether the pod is in stepped (chips) mode right now.
    public let isDecomposed: Bool
    /// Active theme, so a drawer can follow the palette, not just light/dark.
    public let paletteStyle: String
    public let primaryAccentHex: String
    public let borderColorHex: String
    /// Permissions declared in the manifest that the user has currently granted.
    public let grantedPermissions: [String]
    public let theme: PurahExternalThemeTokens?
    /// Active stepped sub-item id when answering a chip context menu request;
    /// `nil` for composite pod calls.
    public let subItemId: String?

    public init(
        pluginId: String,
        hostABIVersion: String = "1",
        capabilities: [String] = PurahExternalPluginABI.capabilities,
        edge: String,
        railWidth: Double,
        slotHeight: Double,
        drawerWidth: Double,
        isExpanded: Bool,
        isPinned: Bool,
        isDark: Bool,
        accentColorHex: String,
        storageDirectoryPath: String,
        visibleSubItemIds: [String] = [],
        isDecomposed: Bool = false,
        paletteStyle: String = "native",
        primaryAccentHex: String = "#00D1FF",
        borderColorHex: String = "#888888",
        grantedPermissions: [String] = [],
        theme: PurahExternalThemeTokens? = nil,
        subItemId: String? = nil
    ) {
        self.pluginId = pluginId
        self.hostABIVersion = hostABIVersion
        self.capabilities = capabilities
        self.edge = edge
        self.railWidth = railWidth
        self.slotHeight = slotHeight
        self.drawerWidth = drawerWidth
        self.isExpanded = isExpanded
        self.isPinned = isPinned
        self.isDark = isDark
        self.accentColorHex = accentColorHex
        self.storageDirectoryPath = storageDirectoryPath
        self.visibleSubItemIds = visibleSubItemIds
        self.isDecomposed = isDecomposed
        self.paletteStyle = paletteStyle
        self.primaryAccentHex = primaryAccentHex
        self.borderColorHex = borderColorHex
        self.grantedPermissions = grantedPermissions
        self.theme = theme
        self.subItemId = subItemId
    }

    enum CodingKeys: String, CodingKey {
        case pluginId, hostABIVersion, capabilities
        case edge, railWidth, slotHeight, drawerWidth
        case isExpanded, isPinned, isDark, accentColorHex, storageDirectoryPath
        case visibleSubItemIds, isDecomposed, paletteStyle, primaryAccentHex, borderColorHex
        case grantedPermissions, theme, subItemId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pluginId = try c.decode(String.self, forKey: .pluginId)
        self.hostABIVersion = try c.decodeIfPresent(String.self, forKey: .hostABIVersion) ?? "1"
        self.capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        self.edge = try c.decodeIfPresent(String.self, forKey: .edge) ?? "right"
        self.railWidth = try c.decodeIfPresent(Double.self, forKey: .railWidth) ?? 8.0
        self.slotHeight = try c.decodeIfPresent(Double.self, forKey: .slotHeight) ?? 60.0
        self.drawerWidth = try c.decodeIfPresent(Double.self, forKey: .drawerWidth) ?? 320.0
        self.isExpanded = try c.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? false
        self.isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        self.isDark = try c.decodeIfPresent(Bool.self, forKey: .isDark) ?? true
        self.accentColorHex = try c.decodeIfPresent(String.self, forKey: .accentColorHex) ?? "#00D1FF"
        self.storageDirectoryPath = try c.decodeIfPresent(String.self, forKey: .storageDirectoryPath) ?? ""
        self.visibleSubItemIds = try c.decodeIfPresent([String].self, forKey: .visibleSubItemIds) ?? []
        self.isDecomposed = try c.decodeIfPresent(Bool.self, forKey: .isDecomposed) ?? false
        self.paletteStyle = try c.decodeIfPresent(String.self, forKey: .paletteStyle) ?? "native"
        self.primaryAccentHex = try c.decodeIfPresent(String.self, forKey: .primaryAccentHex) ?? "#00D1FF"
        self.borderColorHex = try c.decodeIfPresent(String.self, forKey: .borderColorHex) ?? "#888888"
        self.grantedPermissions = try c.decodeIfPresent([String].self, forKey: .grantedPermissions) ?? []
        self.theme = try? c.decodeIfPresent(PurahExternalThemeTokens.self, forKey: .theme)
        self.subItemId = try c.decodeIfPresent(String.self, forKey: .subItemId)
    }

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalContext? {
        let jsonString = String(cString: cString)
        guard let data = jsonString.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahExternalContext.self, from: data)
    }
}

// MARK: - Host Action Callback & Bridge
public typealias PurahABIHostActionCallback = @convention(c) @Sendable (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>?) -> Void

@_cdecl("purahSetHostActionBridge")
public func purahSetHostActionBridge(callback: PurahABIHostActionCallback) {
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            PurahHostBridge.shared.registerCallback(callback)
        }
    } else {
        Task { @MainActor in
            PurahHostBridge.shared.registerCallback(callback)
        }
    }
}

@MainActor
public final class PurahHostBridge {
    public static let shared = PurahHostBridge()

    private var callback: PurahABIHostActionCallback?

    private init() {}

    public func registerCallback(_ callback: PurahABIHostActionCallback) {
        self.callback = callback
    }

    public func expand(pluginId: String, subItemId: String? = nil) {
        invoke(pluginId: pluginId, action: "expand", payload: subItemId)
    }

    public func dismiss(pluginId: String, subItemId: String? = nil) {
        invoke(pluginId: pluginId, action: "dismiss", payload: subItemId)
    }

    public func togglePin(pluginId: String, subItemId: String? = nil) {
        invoke(pluginId: pluginId, action: "togglePin", payload: subItemId)
    }

    /// Plays a host-managed macOS alert sound (e.g. `"Glass"`, `"Tink"`, `"Pop"`),
    /// or the pod's configured alert sound when `sound` is `nil`.
    /// Respects Purah's sound-enabled setting.
    public func playSound(pluginId: String, sound: String? = nil) {
        invoke(pluginId: pluginId, action: "playSound", payload: sound)
    }

    /// Requests user authorization for a capability declared in `manifest.permissions`
    /// (for example `"Calendar"`, `"Reminders"`, `"Microphone"`, `"Hardware Control"`).
    /// Undeclared capabilities are rejected by the host without showing a system prompt.
    public func requestCapability(pluginId: String, permission: String) {
        invoke(pluginId: pluginId, action: "requestCapability", payload: permission)
    }

    public func showToast(pluginId: String, message: String) {
        invoke(pluginId: pluginId, action: "showToast", payload: message)
    }

    public func showWarning(pluginId: String, message: String) {
        invoke(pluginId: pluginId, action: "showWarning", payload: message)
    }

    public func openSettings(pluginId: String) {
        invoke(pluginId: pluginId, action: "openSettings", payload: nil)
    }

    public func performHaptic(pluginId: String, type: String = "alignment") {
        invoke(pluginId: pluginId, action: "performHaptic", payload: type)
    }

    public func requestLayoutRecalculation(pluginId: String) {
        invoke(pluginId: pluginId, action: "requestLayoutRecalculation", payload: nil)
    }

    /// Lightweight push-refresh (ABI v1.1). Signals the host to re-read rail
    /// descriptors, dynamic colors, stepped chips, activity state, and header
    /// slots on the next frame without rebuilding windows.
    public func refresh(pluginId: String) {
        invoke(pluginId: pluginId, action: "refresh", payload: nil)
    }

    /// Activates a pod-level alert on the host rail (ABI v1.1).
    /// Requires `"supportsAlerts": true` in the plugin manifest.
    public func setAlert(
        pluginId: String,
        id: String? = nil,
        title: String? = nil,
        message: String? = nil
    ) {
        if id == nil && title == nil && message == nil {
            invoke(pluginId: pluginId, action: "setAlert", payload: nil)
            return
        }
        struct AlertPayload: Encodable {
            let id: String?
            let title: String?
            let message: String?
        }
        let body = AlertPayload(id: id, title: title, message: message)
        guard let data = try? JSONEncoder().encode(body),
              let json = String(data: data, encoding: .utf8) else { return }
        invoke(pluginId: pluginId, action: "setAlert", payload: json)
    }

    /// Clears or acknowledges an active pod-level alert (ABI v1.1).
    public func clearAlert(pluginId: String, id: String? = nil) {
        guard let id, !id.isEmpty else {
            invoke(pluginId: pluginId, action: "clearAlert", payload: nil)
            return
        }
        struct ClearPayload: Encodable {
            let id: String
        }
        guard let data = try? JSONEncoder().encode(ClearPayload(id: id)),
              let json = String(data: data, encoding: .utf8) else { return }
        invoke(pluginId: pluginId, action: "clearAlert", payload: json)
    }

    /// Opens Purah's themed context menu at `screenPoint` (or the current
    /// mouse location when `nil`) and forwards the clicked item's `id` back
    /// through `purahOnContextMenuAction(contextJSON, actionId)` (ABI v1.1).
    public func showContextMenu(
        pluginId: String,
        items: [PurahExternalMenuItem],
        at screenPoint: CGPoint? = nil
    ) {
        guard !items.isEmpty else { return }
        struct Request: Encodable {
            let items: [PurahExternalMenuItem]
            let x: Double?
            let y: Double?
        }
        let request = Request(
            items: items,
            x: screenPoint.map { Double($0.x) },
            y: screenPoint.map { Double($0.y) }
        )
        guard let data = try? JSONEncoder().encode(request),
              let json = String(data: data, encoding: .utf8) else { return }
        invoke(pluginId: pluginId, action: "showContextMenu", payload: json)
    }

    /// Switch between the composite bar and stepped chips. The host persists
    /// the choice and re-runs layout; this is the same state the Sculptor dock
    /// toggles.
    public func setDecomposed(pluginId: String, _ isDecomposed: Bool) {
        invoke(pluginId: pluginId, action: "setDecomposed", payload: isDecomposed ? "true" : "false")
    }

    /// Ask the AI Assistant for text.
    ///
    /// Requires `"usesAI": true` in the manifest, and the plugin must export
    /// `purahHandleAIResponse(requestId, answer, error)` — the bridge is
    /// fire-and-forget, so that export is the return leg. `privacy:
    /// "localOnly"` refuses rather than downgrade when the person's provider
    /// cannot answer on device.
    public func askAI(
        pluginId: String,
        requestId: String,
        prompt: String,
        system: String? = nil,
        privacy: String = "remote"
    ) {
        struct Request: Encodable {
            let id: String
            let prompt: String
            let system: String?
            let privacy: String
        }
        let request = Request(id: requestId, prompt: prompt, system: system, privacy: privacy)
        guard let data = try? JSONEncoder().encode(request),
              let json = String(data: data, encoding: .utf8) else { return }
        invoke(pluginId: pluginId, action: "askAI", payload: json)
    }

    /// Send a validated cross-pod handoff payload to another enabled Purah pod.
    ///
    /// The host stamps `sourcePluginId = pluginId`, validates size and path
    /// constraints, and routes the payload to `targetPluginId` if mounted.
    public func sendHandoff(
        pluginId: String,
        payload: PurahExternalHandoffPayload,
        targetPluginId: String,
        targetId: String? = nil
    ) {
        struct Envelope: Encodable {
            let payload: PurahExternalHandoffPayload
            let targetPluginId: String
            let targetId: String?
        }
        let envelope = Envelope(payload: payload, targetPluginId: targetPluginId, targetId: targetId)
        guard let data = try? JSONEncoder().encode(envelope),
              let json = String(data: data, encoding: .utf8) else { return }
        invoke(pluginId: pluginId, action: "handoff_send", payload: json)
    }

    /// Requests a privileged AppleSMC charge or fan control change.
    /// Requires `"Hardware Control"` in `manifest.permissions` and an authorized
    /// `PurahSMCHelper` daemon; otherwise rejected by the host capability gate.
    public func setHardwareControl(
        pluginId: String,
        payloadJSON: String
    ) {
        invoke(pluginId: pluginId, action: "setHardwareControl", payload: payloadJSON)
    }

    private func invoke(pluginId: String, action: String, payload: String?) {
        guard let callback else { return }
        pluginId.withCString { pId in
            action.withCString { act in
                if let payload {
                    payload.withCString { pay in
                        callback(pId, act, pay)
                    }
                } else {
                    callback(pId, act, nil)
                }
            }
        }
    }
}

/// Live activity state returned from `purahActivityState`.
/// `"working"` asks the host to render its rail sweep and suppress alerts.
public enum PurahExternalActivityState: String, Codable, Sendable, Equatable {
    case idle
    case working

    public func toCString() -> UnsafePointer<CChar> {
        PurahCStringPool.internStatic(rawValue)
    }
}

/// Menu item descriptor shared by `purahContextMenuItemsJSON` and
/// `PurahHostBridge.shared.showContextMenu(pluginId:items:at:)`.
public struct PurahExternalMenuItem: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var systemImage: String?
    public var isDestructive: Bool?
    public var isSeparator: Bool?

    public init(
        id: String,
        title: String = "",
        systemImage: String? = nil,
        isDestructive: Bool? = nil,
        isSeparator: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.isDestructive = isDestructive
        self.isSeparator = isSeparator
    }

    public static func item(
        id: String,
        title: String,
        systemImage: String? = nil,
        isDestructive: Bool = false
    ) -> PurahExternalMenuItem {
        PurahExternalMenuItem(
            id: id,
            title: title,
            systemImage: systemImage,
            isDestructive: isDestructive ? true : nil,
            isSeparator: nil
        )
    }

    public static func separator(id: String = UUID().uuidString) -> PurahExternalMenuItem {
        PurahExternalMenuItem(id: id, title: "", isSeparator: true)
    }

    public static func encodeListToCString(_ items: [PurahExternalMenuItem]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(items),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

// MARK: - Cross-Pod Handoff Wire Models

/// Handoff target descriptor exported via `purahHandoffTargetsJSON`.
public struct PurahExternalHandoffTarget: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var systemImage: String
    public var acceptedKinds: [String]
    public var autoExpandDrawer: Bool

    public init(
        id: String,
        title: String,
        systemImage: String = "arrow.turn.up.right",
        acceptedKinds: [String],
        autoExpandDrawer: Bool = true
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.acceptedKinds = acceptedKinds
        self.autoExpandDrawer = autoExpandDrawer
    }

    public static func encodeListToCString(_ targets: [PurahExternalHandoffTarget]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(targets),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

/// Cross-pod handoff payload decoded in `purahReceiveHandoff` or sent via `PurahHostBridge.shared.sendHandoff`.
public struct PurahExternalHandoffPayload: Codable, Sendable, Equatable {
    public var kind: String
    public var text: String?
    public var url: String?
    public var filePaths: [String]?
    public var colorHex: String?
    public var title: String?
    public var sourcePluginId: String?
    public var metadata: [String: String]?

    public init(
        kind: String,
        text: String? = nil,
        url: String? = nil,
        filePaths: [String]? = nil,
        colorHex: String? = nil,
        title: String? = nil,
        sourcePluginId: String? = nil,
        metadata: [String: String]? = nil
    ) {
        self.kind = kind
        self.text = text
        self.url = url
        self.filePaths = filePaths
        self.colorHex = colorHex
        self.title = title
        self.sourcePluginId = sourcePluginId
        self.metadata = metadata
    }

    public static func decode(from cString: UnsafePointer<CChar>) -> PurahExternalHandoffPayload? {
        let raw = String(cString: cString)
        guard let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PurahExternalHandoffPayload.self, from: data)
    }
}

// MARK: - Data-Driven Rail & Stepped Wire Models (Host-Owned Chrome)

/// Single segment in a composite gauge rail bar (`purahRailBarStateJSON`).
public struct PurahExternalGaugeSegment: Codable, Sendable, Equatable {
    public var id: String
    public var ratio: Double
    public var colorHex: String?
    public var isAlerting: Bool?

    public init(id: String, ratio: Double, colorHex: String? = nil, isAlerting: Bool? = nil) {
        self.id = id
        self.ratio = ratio
        self.colorHex = colorHex
        self.isAlerting = isAlerting
    }
}

/// Data descriptor for a composite pod's 8pt edge rail bar (`purahRailBarStateJSON`).
///
/// Plugins NEVER render custom views (`NSView` / text / icons) on the 8pt edge rail.
/// Instead, return this JSON state and Purah renders the physical edge pod.
public struct PurahExternalRailBarState: Codable, Sendable, Equatable {
    /// `"solid"` (default) or `"gauge"` / `"segmented"`.
    public var style: String
    public var colorHex: String?
    public var hasContent: Bool
    public var isGradient: Bool
    /// Single-segment fill ratio (`0.0 ... 1.0`) when `style == "gauge"`.
    public var ratio: Double?
    public var isAlerting: Bool?
    public var segments: [PurahExternalGaugeSegment]?
    public var minimumVisibleFill: Double?
    public var accessibilityValueLabel: String?

    public init(
        style: String = "solid",
        colorHex: String? = nil,
        hasContent: Bool = true,
        isGradient: Bool = false,
        ratio: Double? = nil,
        isAlerting: Bool? = nil,
        segments: [PurahExternalGaugeSegment]? = nil,
        minimumVisibleFill: Double? = nil,
        accessibilityValueLabel: String? = nil
    ) {
        self.style = style
        self.colorHex = colorHex
        self.hasContent = hasContent
        self.isGradient = isGradient
        self.ratio = ratio
        self.isAlerting = isAlerting
        self.segments = segments
        self.minimumVisibleFill = minimumVisibleFill
        self.accessibilityValueLabel = accessibilityValueLabel
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

/// Wire model for a single stepped chip (`purahSteppedItemsJSON`).
///
/// In Stepped Mode, the host renders both the 8pt rail chip indicator AND the
/// expanded single-row card shell (26pt icon block, title, badge, subtitle,
/// optional row accessory, and settings/pin tools).
public struct PurahExternalSubItem: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var systemIcon: String
    public var badge: String?
    /// `"normal"`, `"ongoing"`, `"alerting"`, `"inactive"`, or `"running"`.
    public var state: String
    public var gaugeRatio: Double?
    /// `"solid"`, `"segmented"`, `"wave"`, or `"none"`.
    public var gaugeStyle: String
    public var gaugeValue: String?
    public var showsRowFill: Bool
    public var tintColorHex: String?
    public var isPinned: Bool

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        systemIcon: String = "circle.fill",
        badge: String? = nil,
        state: String = "normal",
        gaugeRatio: Double? = nil,
        gaugeStyle: String = "none",
        gaugeValue: String? = nil,
        showsRowFill: Bool = false,
        tintColorHex: String? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.systemIcon = systemIcon
        self.badge = badge
        self.state = state
        self.gaugeRatio = gaugeRatio
        self.gaugeStyle = gaugeStyle
        self.gaugeValue = gaugeValue
        self.showsRowFill = showsRowFill
        self.tintColorHex = tintColorHex
        self.isPinned = isPinned
    }

    public static func encodeListToCString(_ items: [PurahExternalSubItem]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(items),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

/// Wire model for stepped chip layout policy (`purahDecomposedPolicyJSON`).
public struct PurahExternalDecomposedPolicy: Codable, Sendable, Equatable {
    public var maxRailItems: Int
    public var minChipHeight: Double
    public var maxChipHeight: Double
    public var spacing: Double
    /// `"smartFold"`, `"truncate"`, or `"compactScale"`.
    public var overflowStrategy: String

    public init(
        maxRailItems: Int = 4,
        minChipHeight: Double = 44.0,
        maxChipHeight: Double = 185.0,
        spacing: Double = 2.5,
        overflowStrategy: String = "smartFold"
    ) {
        self.maxRailItems = maxRailItems
        self.minChipHeight = minChipHeight
        self.maxChipHeight = maxChipHeight
        self.spacing = spacing
        self.overflowStrategy = overflowStrategy
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

// MARK: - View Retain Helper
@MainActor
public enum PurahViewHost {
    public static func retain<V: View>(_ view: V) -> UnsafeMutableRawPointer {
        Unmanaged.passRetained(NSHostingView(rootView: view)).toOpaque()
    }
}

// MARK: - Declarative Settings Schema Models & Helpers

public struct PurahExternalSettingOption: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct PurahExternalSettingItem: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var type: String // "toggle", "segmented", "pills", "slider", "stepper", "button", "info"
    public var boolValue: Bool?
    public var stringValue: String?
    public var doubleValue: Double?
    public var minValue: Double?
    public var maxValue: Double?
    public var step: Double?
    public var badgeText: String?
    public var options: [PurahExternalSettingOption]?
    public var buttonTitle: String?
    public var systemIcon: String?
    public var role: String? // "default", "accent", "destructive"

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        type: String,
        boolValue: Bool? = nil,
        stringValue: String? = nil,
        doubleValue: Double? = nil,
        minValue: Double? = nil,
        maxValue: Double? = nil,
        step: Double? = nil,
        badgeText: String? = nil,
        options: [PurahExternalSettingOption]? = nil,
        buttonTitle: String? = nil,
        systemIcon: String? = nil,
        role: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.type = type
        self.boolValue = boolValue
        self.stringValue = stringValue
        self.doubleValue = doubleValue
        self.minValue = minValue
        self.maxValue = maxValue
        self.step = step
        self.badgeText = badgeText
        self.options = options
        self.buttonTitle = buttonTitle
        self.systemIcon = systemIcon
        self.role = role
    }

    public static func toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "toggle", boolValue: isOn)
    }

    public static func segmented(
        id: String,
        title: String,
        subtitle: String? = nil,
        options: [PurahExternalSettingOption],
        selectedId: String
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "segmented", stringValue: selectedId, options: options)
    }

    public static func pills(
        id: String,
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        options: [PurahExternalSettingOption],
        selectedId: String
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "pills", stringValue: selectedId, badgeText: badgeText, options: options)
    }

    public static func slider(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        badgeText: String? = nil
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "slider", doubleValue: value, minValue: range.lowerBound, maxValue: range.upperBound, step: step, badgeText: badgeText)
    }

    public static func stepper(
        id: String,
        title: String,
        subtitle: String? = nil,
        value: Double,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        badgeText: String? = nil
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "stepper", doubleValue: value, minValue: range.lowerBound, maxValue: range.upperBound, step: step, badgeText: badgeText)
    }

    public static func button(
        id: String,
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        systemIcon: String? = nil,
        role: String? = nil
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "button", buttonTitle: buttonTitle, systemIcon: systemIcon, role: role)
    }

    public static func info(
        id: String,
        title: String,
        subtitle: String? = nil,
        valueText: String,
        systemIcon: String? = nil
    ) -> PurahExternalSettingItem {
        PurahExternalSettingItem(id: id, title: title, subtitle: subtitle, type: "info", stringValue: valueText, systemIcon: systemIcon)
    }
}

public struct PurahExternalSettingSection: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var icon: String
    public var iconColorHex: String?
    public var items: [PurahExternalSettingItem]

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        icon: String = "gearshape.fill",
        iconColorHex: String? = nil,
        items: [PurahExternalSettingItem] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColorHex = iconColorHex
        self.items = items
    }

    public static func encodeListToCString(_ sections: [PurahExternalSettingSection]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(sections),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

// MARK: - Reusable Custom Settings Card & Row Components (Layer 3)

public struct PurahExternalSettingsCard<Content: View>: View {
    public let title: String
    public var subtitle: String?
    public let icon: String
    public var iconColor: Color?
    public var theme: PurahExternalThemeTokens?
    @ViewBuilder public let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    public init(
        title: String,
        subtitle: String? = nil,
        icon: String = "gearshape.fill",
        iconColor: Color? = nil,
        theme: PurahExternalThemeTokens? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
        self.theme = theme
        self.content = content
    }

    public var body: some View {
        let isDark = colorScheme == .dark
        let accent = iconColor ?? theme?.primaryAccent ?? Color.accentColor
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let design = theme?.fontDesign ?? .rounded
        let radius = CGFloat(theme?.cardRadius ?? 10)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let cardFill = theme?.cardFill ?? Color.primary.opacity(isDark ? 0.065 : 0.045)
        let borderColor = theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.14 : 0.10)
        let borderWidth = CGFloat(theme?.borderWidth ?? 1.0)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: CGFloat(theme?.controlRadius ?? 6), style: .continuous)
                        .fill(accent.opacity(0.12))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(accent)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(theme?.displayFont(size: 12, weight: .bold)
                              ?? .system(size: 12, weight: .bold, design: design))
                        .tracking(CGFloat(theme?.titleTracking ?? 0))
                        .textCase(theme?.uppercaseSectionLabels == true ? .uppercase : nil)
                        .foregroundColor(ink)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(theme?.bodyFont(size: 9.5)
                                  ?? .system(size: 9.5, design: design))
                            .foregroundColor(secondary)
                    }
                }

                Spacer()
            }

            Divider()
                .background(borderColor.opacity(0.6))

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(cardFill))
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(borderColor, lineWidth: borderWidth)
        )
    }
}

public struct PurahExternalSettingToggleRow: View {
    public let title: String
    public var subtitle: String?
    public var theme: PurahExternalThemeTokens?
    @Binding public var isOn: Bool

    public init(
        title: String,
        subtitle: String? = nil,
        theme: PurahExternalThemeTokens? = nil,
        isOn: Binding<Bool>
    ) {
        self.title = title
        self.subtitle = subtitle
        self.theme = theme
        self._isOn = isOn
    }

    public var body: some View {
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let accent = theme?.primaryAccent ?? Color.accentColor
        let design = theme?.fontDesign ?? .rounded
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(theme?.bodyFont(size: 11.5, weight: .medium)
                          ?? .system(size: 11.5, weight: .medium, design: design))
                    .foregroundColor(ink)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(theme?.bodyFont(size: 9.5)
                              ?? .system(size: 9.5, design: design))
                        .foregroundColor(secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .tint(accent)
                .accessibilityLabel(title)
        }
    }
}

public struct PurahExternalSettingPillPickerRow<T: Hashable>: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    public var theme: PurahExternalThemeTokens?
    public let options: [T]
    @Binding public var selection: T
    public let titleForOption: (T) -> String

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        theme: PurahExternalThemeTokens? = nil,
        options: [T],
        selection: Binding<T>,
        titleForOption: @escaping (T) -> String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self.theme = theme
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
    }

    public var body: some View {
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let accent = theme?.primaryAccent ?? Color.accentColor
        let design = theme?.fontDesign ?? .rounded
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(theme?.bodyFont(size: 11.5, weight: .medium)
                              ?? .system(size: 11.5, weight: .medium, design: design))
                        .foregroundColor(ink)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(theme?.bodyFont(size: 9.5)
                                  ?? .system(size: 9.5, design: design))
                            .foregroundColor(secondary)
                    }
                }

                Spacer()

                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(theme?.monoFont(size: 10, weight: .bold)
                              ?? .system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(accent)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(options, id: \.self) { opt in
                        let isSelected = (selection == opt)
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                selection = opt
                            }
                        } label: {
                            Text(titleForOption(opt))
                                .font(theme?.bodyFont(size: 10, weight: isSelected ? .bold : .medium)
                                      ?? .system(size: 10, weight: isSelected ? .bold : .medium, design: design))
                                .foregroundColor(isSelected ? purahContrastInk(on: accent) : ink)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? accent : ink.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(isSelected ? accent : ink.opacity(0.12), lineWidth: isSelected ? 1.2 : 0.6)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

public struct PurahExternalSettingSliderRow: View {
    public let title: String
    public var subtitle: String?
    public var theme: PurahExternalThemeTokens?
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public var step: Double
    public let valueBadgeText: String

    public init(
        title: String,
        subtitle: String? = nil,
        theme: PurahExternalThemeTokens? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        valueBadgeText: String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.theme = theme
        self._value = value
        self.range = range
        self.step = step
        self.valueBadgeText = valueBadgeText
    }

    public var body: some View {
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let accent = theme?.primaryAccent ?? Color.accentColor
        let design = theme?.fontDesign ?? .rounded
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(theme?.bodyFont(size: 11.5, weight: .medium)
                              ?? .system(size: 11.5, weight: .medium, design: design))
                        .foregroundColor(ink)

                    if let sub = subtitle {
                        Text(sub)
                            .font(theme?.bodyFont(size: 9.5)
                                  ?? .system(size: 9.5, design: design))
                            .foregroundColor(secondary)
                    }
                }

                Spacer()

                Text(valueBadgeText)
                    .font(theme?.monoFont(size: 10.5, weight: .semibold)
                          ?? .system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(accent.opacity(0.12))
                    .cornerRadius(5)
            }

            Slider(value: $value, in: range, step: step)
                .tint(accent)
                .accessibilityLabel(title)
        }
    }
}

public struct PurahExternalSettingStepperRow: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    public var theme: PurahExternalThemeTokens?
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let step: Double

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        theme: PurahExternalThemeTokens? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1.0
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self.theme = theme
        self._value = value
        self.range = range
        self.step = step
    }

    public var body: some View {
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let accent = theme?.primaryAccent ?? Color.accentColor
        let design = theme?.fontDesign ?? .rounded
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(theme?.bodyFont(size: 11.5, weight: .medium)
                          ?? .system(size: 11.5, weight: .medium, design: design))
                    .foregroundColor(ink)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(theme?.bodyFont(size: 9.5)
                              ?? .system(size: 9.5, design: design))
                        .foregroundColor(secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(theme?.monoFont(size: 11, weight: .bold)
                              ?? .system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(accent)
                }

                Stepper("", value: $value, in: range, step: step)
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(accent)
            }
        }
    }
}

public struct PurahExternalSettingActionRow: View {
    public let title: String
    public var subtitle: String?
    public let buttonTitle: String
    public var systemIcon: String?
    public var role: String?
    public var theme: PurahExternalThemeTokens?
    public let action: () -> Void

    public init(
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        systemIcon: String? = nil,
        role: String? = nil,
        theme: PurahExternalThemeTokens? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.buttonTitle = buttonTitle
        self.systemIcon = systemIcon
        self.role = role
        self.theme = theme
        self.action = action
    }

    public var body: some View {
        let ink = theme?.primaryInk ?? Color.primary
        let secondary = theme?.secondaryInk ?? Color.secondary
        let accent = theme?.primaryAccent ?? Color.accentColor
        let danger = theme?.dangerAccent ?? Color.red
        let design = theme?.fontDesign ?? .rounded
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(theme?.bodyFont(size: 11.5, weight: .medium)
                          ?? .system(size: 11.5, weight: .medium, design: design))
                    .foregroundColor(ink)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(theme?.bodyFont(size: 9.5)
                              ?? .system(size: 9.5, design: design))
                        .foregroundColor(secondary)
                }
            }

            Spacer(minLength: 8)

            Button(action: action) {
                HStack(spacing: 4) {
                    if let icon = systemIcon, !icon.isEmpty {
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .semibold))
                    }
                    Text(buttonTitle)
                        .font(theme?.bodyFont(size: 10.5, weight: .semibold)
                              ?? .system(size: 10.5, weight: .semibold, design: design))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(role == "destructive" ? danger.opacity(0.15) : (role == "accent" ? accent.opacity(0.15) : ink.opacity(0.06)))
                )
                .foregroundColor(role == "destructive" ? danger : (role == "accent" ? accent : ink))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(role == "destructive" ? danger.opacity(0.4) : (role == "accent" ? accent.opacity(0.4) : ink.opacity(0.15)), lineWidth: 0.8)
                )
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Declarative Drawer Header Models

public struct PurahExternalHeaderMenuOption: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var systemIcon: String?
    public var isSelected: Bool
    public var isDisabled: Bool

    public init(
        id: String,
        title: String,
        systemIcon: String? = nil,
        isSelected: Bool = false,
        isDisabled: Bool = false
    ) {
        self.id = id
        self.title = title
        self.systemIcon = systemIcon
        self.isSelected = isSelected
        self.isDisabled = isDisabled
    }
}

public struct PurahExternalHeaderAccessory: Codable, Sendable, Equatable {
    public var text: String
    public var systemIcon: String?
    public var colorHex: String?
    public var isSelected: Bool
    public var isEmphasized: Bool
    public var menuOptions: [PurahExternalHeaderMenuOption]?

    public init(
        text: String,
        systemIcon: String? = nil,
        colorHex: String? = nil,
        isSelected: Bool = false,
        isEmphasized: Bool = false,
        menuOptions: [PurahExternalHeaderMenuOption]? = nil
    ) {
        self.text = text
        self.systemIcon = systemIcon
        self.colorHex = colorHex
        self.isSelected = isSelected
        self.isEmphasized = isEmphasized
        self.menuOptions = menuOptions
    }

    public static func badge(
        _ text: String,
        colorHex: String? = nil,
        isSelected: Bool = false
    ) -> PurahExternalHeaderAccessory {
        PurahExternalHeaderAccessory(
            text: text,
            colorHex: colorHex,
            isSelected: isSelected
        )
    }

    public static func menu(
        text: String,
        systemIcon: String? = nil,
        colorHex: String? = nil,
        isEmphasized: Bool = false,
        options: [PurahExternalHeaderMenuOption]
    ) -> PurahExternalHeaderAccessory {
        PurahExternalHeaderAccessory(
            text: text,
            systemIcon: systemIcon,
            colorHex: colorHex,
            isEmphasized: isEmphasized,
            menuOptions: options
        )
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

public struct PurahExternalHeaderTrailingItem: Identifiable, Codable, Sendable, Equatable {
    public var id: String
    public var systemIcon: String
    public var help: String
    public var colorHex: String?
    public var isActive: Bool
    public var isEmphasized: Bool
    public var isDestructive: Bool
    public var menuOptions: [PurahExternalHeaderMenuOption]?

    public init(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        isDestructive: Bool = false,
        menuOptions: [PurahExternalHeaderMenuOption]? = nil
    ) {
        self.id = id
        self.systemIcon = systemIcon
        self.help = help
        self.colorHex = colorHex
        self.isActive = isActive
        self.isEmphasized = isEmphasized
        self.isDestructive = isDestructive
        self.menuOptions = menuOptions
    }

    public static func button(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        isDestructive: Bool = false
    ) -> PurahExternalHeaderTrailingItem {
        PurahExternalHeaderTrailingItem(
            id: id,
            systemIcon: systemIcon,
            help: help,
            colorHex: colorHex,
            isActive: isActive,
            isEmphasized: isEmphasized,
            isDestructive: isDestructive
        )
    }

    public static func menu(
        id: String,
        systemIcon: String,
        help: String,
        colorHex: String? = nil,
        isActive: Bool = false,
        isEmphasized: Bool = false,
        options: [PurahExternalHeaderMenuOption]
    ) -> PurahExternalHeaderTrailingItem {
        PurahExternalHeaderTrailingItem(
            id: id,
            systemIcon: systemIcon,
            help: help,
            colorHex: colorHex,
            isActive: isActive,
            isEmphasized: isEmphasized,
            menuOptions: options
        )
    }

    public static func encodeListToCString(_ items: [PurahExternalHeaderTrailingItem]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(items),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

// MARK: - Parametric Surface Primitives (C-ABI v3)

private enum PurahExternalParametricColorResolver {
    static func shadowColor(
        for layer: PurahExternalShadowLayerSpec,
        theme: PurahExternalThemeTokens?,
        isDark: Bool,
        opacityMultiplier: Double = 1.0,
        isInnerShadow: Bool = false
    ) -> Color {
        let clampedMult = max(0.0, opacityMultiplier)
        let isHardOffset = layer.radius <= 0.01
        let spec = theme?.resolvedSurfaceSpec

        switch layer.colorRole {
        case "ambientDark":
            let base: Color
            if isDark {
                base = Color.black
            } else if theme?.backdropMode == "opaqueMatte" {
                base = spec?.recessedFillStyle == "tintedSameSurface"
                    ? Color(hex: "#9EA7B8")
                    : Color(hex: "#524634")
            } else {
                base = Color.black
            }
            let polarityFactor: Double
            if isHardOffset {
                polarityFactor = 1.0
            } else if isInnerShadow {
                polarityFactor = isDark ? 1.0 : 0.62
            } else {
                polarityFactor = isDark ? 1.15 : 0.60
            }
            return base.opacity(min(1.0, layer.opacity * polarityFactor * clampedMult))

        case "specularLight":
            let base = Color(hex: theme?.specularBorderHex ?? "#FFFFFF")
            let polarityFactor: Double
            if isHardOffset {
                polarityFactor = 1.0
            } else if isInnerShadow {
                polarityFactor = isDark ? 0.16 : 0.94
            } else {
                polarityFactor = isDark ? 0.12 : 0.92
            }
            return base.opacity(min(1.0, layer.opacity * polarityFactor * clampedMult))

        case "primaryInk":
            let base = theme?.primaryInk ?? Color.primary
            return base.opacity(min(1.0, layer.opacity * clampedMult))

        case "accent":
            let base = theme?.primaryAccent ?? Color.accentColor
            return base.opacity(min(1.0, layer.opacity * clampedMult))

        case "customHex":
            return Color(hex: layer.customHex ?? "#000000").opacity(min(1.0, layer.opacity * clampedMult))

        default:
            return Color.black.opacity(min(1.0, layer.opacity * clampedMult))
        }
    }

    static func strokeBaseColor(
        for pass: PurahExternalStrokePassSpec,
        theme: PurahExternalThemeTokens?,
        isDark: Bool,
        borderColorOverride: Color? = nil
    ) -> Color {
        switch pass.colorRole {
        case "border":
            return borderColorOverride ?? theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.16 : 0.12)
        case "specularWhite":
            return theme?.specularBorder ?? Color.white.opacity(isDark ? 0.18 : 0.72)
        case "primaryInk":
            return theme?.primaryInk ?? Color.primary
        case "accent":
            return theme?.primaryAccent ?? Color.accentColor
        case "customHex":
            return Color(hex: pass.customHex ?? "#000000")
        default:
            return borderColorOverride ?? theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.16 : 0.12)
        }
    }

    static func pillowDarkCounterColor(isDark: Bool) -> Color {
        isDark ? Color.black.opacity(0.68) : Color(hex: "#B5BDCB").opacity(0.62)
    }

    static func pillowLightCounterColor(theme: PurahExternalThemeTokens?, isDark: Bool) -> Color {
        Color(hex: theme?.specularBorderHex ?? "#FFFFFF").opacity(isDark ? 0.14 : 0.92)
    }
}

private struct PurahExternalSeatedShadowStackBackground<S: Shape>: View {
    let shape: S
    let baseFill: Color
    let shadows: [PurahExternalShadowLayerSpec]
    let theme: PurahExternalThemeTokens?
    let isDark: Bool
    var opacityMultiplier: Double = 1.0
    var radiusScale: CGFloat = 1.0
    var offsetScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            if shadows.isEmpty || opacityMultiplier <= 0.001 {
                shape.fill(baseFill)
            } else {
                ForEach(Array(shadows.enumerated()), id: \.offset) { _, layer in
                    if layer.opacity > 0.001 {
                        let color = PurahExternalParametricColorResolver.shadowColor(
                            for: layer,
                            theme: theme,
                            isDark: isDark,
                            opacityMultiplier: opacityMultiplier,
                            isInnerShadow: false
                        )
                        let resolvedRadius = layer.radius <= 0.01 ? 0 : max(0, layer.radius * radiusScale)
                        shape
                            .fill(baseFill)
                            .shadow(
                                color: color,
                                radius: resolvedRadius,
                                x: layer.x * offsetScale,
                                y: layer.y * offsetScale
                            )
                    }
                }
                shape.fill(baseFill)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct PurahExternalInnerShadowStackOverlay<S: Shape>: View {
    let shape: S
    let shadows: [PurahExternalShadowLayerSpec]
    let theme: PurahExternalThemeTokens?
    let isDark: Bool
    var opacityMultiplier: Double = 1.0
    var invertForPressed: Bool = false

    var body: some View {
        if !shadows.isEmpty && opacityMultiplier > 0.001 {
            ZStack {
                ForEach(Array(shadows.enumerated()), id: \.offset) { _, layer in
                    if layer.opacity > 0.001 {
                        innerShadowLayer(layer)
                    }
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func innerShadowLayer(_ layer: PurahExternalShadowLayerSpec) -> some View {
        let ox = invertForPressed ? -layer.x : layer.x
        let oy = invertForPressed ? -layer.y : layer.y
        let color = PurahExternalParametricColorResolver.shadowColor(
            for: layer,
            theme: theme,
            isDark: isDark,
            opacityMultiplier: opacityMultiplier,
            isInnerShadow: true
        )

        if layer.radius <= 0.01 {
            let strokeWidth = max(1.5, hypot(ox, oy) * 1.6)
            shape
                .stroke(color, lineWidth: strokeWidth)
                .padding(-strokeWidth * 0.5)
                .offset(x: ox, y: oy)
        } else {
            let strokeWidth = max(3.5, min(layer.radius * 1.45, 11.0))
            let blurRadius = max(0.8, min(layer.radius * 0.52, 4.5))
            let pushX = ox * (layer.radius >= 5.0 ? 1.85 : 1.15)
            let pushY = oy * (layer.radius >= 5.0 ? 1.85 : 1.15)
            shape
                .stroke(color, lineWidth: strokeWidth)
                .padding(-strokeWidth * 0.48)
                .offset(x: pushX, y: pushY)
                .blur(radius: blurRadius)
        }
    }
}

private struct PurahExternalStrokeStackOverlay<S: InsettableShape>: View {
    let shape: S
    let strokes: [PurahExternalStrokePassSpec]
    let theme: PurahExternalThemeTokens?
    let isDark: Bool
    var borderColorOverride: Color? = nil
    var borderWidthBoost: CGFloat = 0.0
    var opacityMultiplier: Double = 1.0
    var invertForPressed: Bool = false

    var body: some View {
        if !strokes.isEmpty {
            ZStack {
                ForEach(Array(strokes.enumerated()), id: \.offset) { _, pass in
                    if pass.width > 0.001 && (pass.primaryOpacity > 0.001 || pass.secondaryOpacity > 0.001) {
                        strokePassView(pass)
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func strokePassView(_ pass: PurahExternalStrokePassSpec) -> some View {
        let resolvedWidth = pass.colorRole == "border"
            ? max(0.4, pass.width + borderWidthBoost)
            : pass.width
        let gradient = strokeStyleGradient(for: pass)

        if pass.dashPattern.isEmpty {
            shape
                .strokeBorder(gradient, lineWidth: resolvedWidth)
                .padding(pass.inset)
        } else {
            shape
                .inset(by: resolvedWidth * 0.5)
                .stroke(
                    gradient,
                    style: StrokeStyle(
                        lineWidth: resolvedWidth,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: pass.dashPattern
                    )
                )
                .padding(pass.inset)
        }
    }

    private func strokeStyleGradient(for pass: PurahExternalStrokePassSpec) -> LinearGradient {
        let mult = max(0.0, opacityMultiplier)
        let baseColor = PurahExternalParametricColorResolver.strokeBaseColor(
            for: pass,
            theme: theme,
            isDark: isDark,
            borderColorOverride: borderColorOverride
        )
        let crispness = theme?.resolvedSurfaceSpec.sheenSpecularCrispness ?? 0.42

        switch pass.gradientMode {
        case "topDownSpecular":
            let topAlpha = min(1.0, pass.primaryOpacity * mult)
            let bottomAlpha = min(1.0, pass.secondaryOpacity * mult)
            let midLocation: CGFloat = crispness >= 0.72 ? 0.16 : 0.42
            let midFactor: Double = crispness >= 0.72 ? 0.22 : 0.25
            let endLocation: CGFloat = (bottomAlpha > 0.001 || crispness < 0.72) ? 1.0 : 0.34
            return LinearGradient(
                stops: [
                    .init(color: baseColor.opacity(topAlpha), location: 0.0),
                    .init(color: baseColor.opacity(topAlpha * midFactor), location: midLocation),
                    .init(
                        color: bottomAlpha > 0.001 ? baseColor.opacity(bottomAlpha) : Color.clear,
                        location: endLocation
                    )
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        case "diagonalPillow":
            let lightSide: Color
            let darkSide: Color
            if pass.colorRole == "specularWhite" {
                lightSide = PurahExternalParametricColorResolver.pillowLightCounterColor(theme: theme, isDark: isDark)
                    .opacity(min(1.0, pass.primaryOpacity * mult))
                darkSide = PurahExternalParametricColorResolver.pillowDarkCounterColor(isDark: isDark)
                    .opacity(min(1.0, pass.secondaryOpacity * mult))
            } else {
                lightSide = baseColor.opacity(min(1.0, pass.primaryOpacity * mult))
                darkSide = baseColor.opacity(min(1.0, pass.secondaryOpacity * mult))
            }
            let startColor = invertForPressed ? darkSide : lightSide
            let endColor = invertForPressed ? lightSide : darkSide
            return LinearGradient(
                colors: [startColor, Color.clear, endColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        case "topBottomContact":
            let topAlpha = min(1.0, pass.primaryOpacity * mult)
            let bottomAlpha = min(1.0, pass.secondaryOpacity * mult)
            let contactColor: Color
            if pass.colorRole == "primaryInk" {
                let inkBase = isDark ? Color.black : (theme?.primaryInk ?? Color.primary)
                let polarityScale: Double = isDark ? 0.90 : 0.55
                contactColor = inkBase.opacity(min(1.0, bottomAlpha * polarityScale))
            } else if pass.colorRole == "specularWhite" {
                let polarityScale: Double = isDark ? 0.36 : 0.92
                contactColor = Color(hex: theme?.specularBorderHex ?? "#FFFFFF")
                    .opacity(min(1.0, bottomAlpha * polarityScale))
            } else {
                contactColor = baseColor.opacity(bottomAlpha)
            }
            return LinearGradient(
                stops: [
                    .init(color: topAlpha > 0.001 ? baseColor.opacity(topAlpha) : Color.clear, location: 0.0),
                    .init(color: Color.clear, location: 0.70),
                    .init(color: contactColor, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

        default:
            let alpha = min(1.0, pass.primaryOpacity * mult)
            let c = baseColor.opacity(alpha)
            return LinearGradient(colors: [c, c], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Theme-aware elevated card container for external plugin views.
/// Driven strictly by the parametric `surfaceSpec` shadow and stroke stacks.
public struct PurahExternalElevatedCard<Content: View>: View {
    public let context: PurahExternalContext?
    public let cornerRadius: CGFloat?
    @ViewBuilder public let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    public init(
        context: PurahExternalContext?,
        cornerRadius: CGFloat? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.context = context
        self.cornerRadius = cornerRadius
        self.content = content
    }

    public var body: some View {
        let theme = context?.theme
        let isDark = context?.isDark ?? (colorScheme == .dark)
        let radius = cornerRadius ?? CGFloat(theme?.cardRadius ?? 10)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = theme?.cardFill ?? Color.primary.opacity(isDark ? 0.08 : 0.05)
        let sheen = theme?.resolvedTopLightSheenStrength ?? 0.35
        let spec = theme?.resolvedSurfaceSpec ?? PurahExternalSurfaceSpec()

        content()
            .padding(10)
            .background(
                ZStack {
                    shape.fill(fill)
                    if sheen > 0.01 {
                        LinearGradient(
                            colors: [
                                Color.white.opacity((isDark ? 0.07 : 0.20) * sheen),
                                Color.clear,
                                Color.black.opacity((isDark ? 0.12 : 0.04) * sheen)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .clipShape(shape)
                    }
                }
                .allowsHitTesting(false)
            )
            .clipShape(shape)
            .overlay(
                ZStack {
                    PurahExternalInnerShadowStackOverlay(
                        shape: shape,
                        shadows: spec.cardInnerShadows,
                        theme: theme,
                        isDark: isDark
                    )
                    PurahExternalStrokeStackOverlay(
                        shape: shape,
                        strokes: spec.cardStrokes,
                        theme: theme,
                        isDark: isDark
                    )
                }
                .allowsHitTesting(false)
            )
            .background {
                PurahExternalSeatedShadowStackBackground(
                    shape: shape,
                    baseFill: fill,
                    shadows: spec.cardOuterShadows,
                    theme: theme,
                    isDark: isDark
                )
            }
    }
}

/// Physical recessed/sunken well container for external plugin search fields
/// and inputs, driven strictly by parametric `surfaceSpec` tokens.
public struct PurahExternalRecessedField<Content: View>: View {
    public let context: PurahExternalContext?
    public let cornerRadius: CGFloat?
    public let isFocused: Bool
    @ViewBuilder public let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    public init(
        context: PurahExternalContext?,
        cornerRadius: CGFloat? = nil,
        isFocused: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.context = context
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
        self.content = content
    }

    public var body: some View {
        let theme = context?.theme
        let isDark = context?.isDark ?? (colorScheme == .dark)
        let radius = cornerRadius ?? CGFloat(theme?.controlRadius ?? 6)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let spec = theme?.resolvedSurfaceSpec ?? PurahExternalSurfaceSpec()
        let isTintedSameSurface = spec.recessedFillStyle == "tintedSameSurface"
        let interiorFill: Color = {
            if isTintedSameSurface {
                return theme?.cardFill ?? Color.primary.opacity(isDark ? 0.10 : 0.06)
            }
            if isDark {
                return theme?.surface0Hex != nil
                    ? Color(hex: theme!.surface0Hex).opacity(0.92)
                    : Color.black.opacity(0.28)
            }
            return Color(hex: theme?.controlFillHex ?? "#DFE2E6").opacity(0.92)
        }()
        let accent = theme?.primaryAccent ?? Color.accentColor

        content()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    shape.fill(interiorFill)
                    if !isDark && !isTintedSameSurface {
                        shape.fill(Color.black.opacity(0.035))
                    }
                    PurahExternalInnerShadowStackOverlay(
                        shape: shape,
                        shadows: spec.wellInnerShadows,
                        theme: theme,
                        isDark: isDark
                    )
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            )
            .clipShape(shape)
            .overlay(
                PurahExternalStrokeStackOverlay(
                    shape: shape,
                    strokes: spec.wellStrokes,
                    theme: theme,
                    isDark: isDark,
                    borderColorOverride: isFocused ? accent.opacity(0.68) : nil,
                    borderWidthBoost: isFocused ? 0.30 : 0.0
                )
            )
    }
}

/// Tactile keycap button for external plugins matching host keycap shadows,
/// multi-pass strokes, and parametric press kinematics.
public struct PurahExternalTactileButton<Label: View>: View {
    public let context: PurahExternalContext?
    public let action: () -> Void
    @ViewBuilder public let label: () -> Label

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        context: PurahExternalContext?,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.context = context
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
        }
        .buttonStyle(PurahExternalTactileButtonStyle(
            context: context,
            fallbackIsDark: colorScheme == .dark,
            reduceMotion: reduceMotion
        ))
    }
}

private struct PurahExternalTactileButtonStyle: ButtonStyle {
    let context: PurahExternalContext?
    let fallbackIsDark: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        PurahExternalTactileButtonBody(
            configuration: configuration,
            context: context,
            fallbackIsDark: fallbackIsDark,
            reduceMotion: reduceMotion
        )
    }
}

private struct PurahExternalTactileButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let context: PurahExternalContext?
    let fallbackIsDark: Bool
    let reduceMotion: Bool

    @State private var isHovered = false

    var body: some View {
        let theme = context?.theme
        let isDark = context?.isDark ?? fallbackIsDark
        let radius = CGFloat(theme?.controlRadius ?? 6)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = theme?.controlElevatedFill ?? Color.primary.opacity(isDark ? 0.14 : 0.08)
        let spec = theme?.resolvedSurfaceSpec ?? PurahExternalSurfaceSpec()
        let kinematics = spec.kinematics
        let isPressed = configuration.isPressed
        let activeScale: CGFloat = isPressed ? kinematics.pressScale : (isHovered ? kinematics.hoverScale : 1.0)
        let activeOffsetX: CGFloat = isPressed ? kinematics.pressOffsetX : 0.0
        let activeOffsetY: CGFloat = isPressed ? kinematics.pressOffsetY : 0.0
        let shadowMult: Double = isPressed ? 0.25 : 1.0
        let radiusScale: CGFloat = isPressed ? 0.45 : (isHovered ? 1.15 : 1.0)

        configuration.label
            .background(
                PurahExternalSeatedShadowStackBackground(
                    shape: shape,
                    baseFill: fill,
                    shadows: spec.buttonOuterShadows,
                    theme: theme,
                    isDark: isDark,
                    opacityMultiplier: shadowMult,
                    radiusScale: radiusScale
                )
            )
            .overlay(
                ZStack {
                    PurahExternalInnerShadowStackOverlay(
                        shape: shape,
                        shadows: spec.cardInnerShadows,
                        theme: theme,
                        isDark: isDark,
                        invertForPressed: isPressed
                    )
                    PurahExternalStrokeStackOverlay(
                        shape: shape,
                        strokes: spec.buttonStrokes,
                        theme: theme,
                        isDark: isDark,
                        borderWidthBoost: isHovered ? CGFloat(kinematics.hoverBorderBoost * 0.5) : 0.0,
                        opacityMultiplier: isPressed ? 0.72 : (isHovered ? min(1.35, 1.0 + kinematics.hoverBorderBoost) : 1.0),
                        invertForPressed: isPressed
                    )
                }
                .allowsHitTesting(false)
            )
            .offset(x: activeOffsetX, y: activeOffsetY)
            .scaleEffect(activeScale)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

/// Zero-dependency, zero-hit-test AppKit anchor placed behind a SwiftUI text
/// field well to deterministically focus its embedded `NSTextField` inside
/// Purah's non-activating rail windows (`LSUIElement` accessory app).
///
/// Never intercepts pointer events (`hitTest(_:) -> nil`) and only activates
/// the app / key window on an explicit non-zero trigger change — never on hover.
@MainActor
public final class PurahExternalAutoFocusAnchorNSView: NSView {
    public var lastTrigger: Int = 0

    private var pendingFocus: Bool = false
    private var pendingSelectAll: Bool = false
    private var focusGeneration: UInt64 = 0
    private var scheduledWorkItem: DispatchWorkItem?
    private var retryWorkItem: DispatchWorkItem?

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelScheduledWork()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil && pendingFocus {
            pendingFocus = false
            focusEmbeddedTextField(selectAll: pendingSelectAll)
        }
    }

    public func cancelPendingFocus() {
        pendingFocus = false
        cancelScheduledWork()
    }

    private func cancelScheduledWork() {
        focusGeneration &+= 1
        scheduledWorkItem?.cancel()
        scheduledWorkItem = nil
        retryWorkItem?.cancel()
        retryWorkItem = nil
    }

    public func requestFocus(selectAll: Bool) {
        pendingSelectAll = selectAll
        guard window != nil else {
            pendingFocus = true
            return
        }
        pendingFocus = false
        focusEmbeddedTextField(selectAll: selectAll)
    }

    public func focusEmbeddedTextField(selectAll: Bool) {
        cancelScheduledWork()
        let token = focusGeneration

        let primary = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.focusGeneration == token, let window = self.window else { return }
                self.scheduledWorkItem = nil
                if let textField = Self.findEditableTextField(near: self) {
                    Self.applyFocus(to: textField, in: window, selectAll: selectAll)
                    return
                }

                let retry = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.focusGeneration == token, let window = self.window else { return }
                        self.retryWorkItem = nil
                        if let textField = Self.findEditableTextField(near: self) {
                            Self.applyFocus(to: textField, in: window, selectAll: selectAll)
                        }
                    }
                }
                self.retryWorkItem = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: retry)
            }
        }
        scheduledWorkItem = primary
        DispatchQueue.main.async(execute: primary)
    }

    public static func findEditableTextField(near anchor: NSView) -> NSTextField? {
        var current = anchor.superview
        var depth = 0
        while let container = current, depth < 4 {
            let candidates = collectEditableTextFields(in: container)
            if !candidates.isEmpty {
                if let matched = matchCandidate(candidates, for: anchor, in: container) {
                    return matched
                }
                if depth < 2 {
                    return candidates[0]
                }
            }
            current = container.superview
            depth += 1
        }
        return nil
    }

    public static func applyFocus(to textField: NSTextField, in window: NSWindow, selectAll: Bool) {
        NSApp?.activate(ignoringOtherApps: true)

        if !window.isKeyWindow {
            if window is NSPanel && window.styleMask.contains(.nonactivatingPanel) {
                window.makeKey()
            } else {
                window.makeKeyAndOrderFront(nil)
            }
        }

        let alreadyEditing = textField.currentEditor() != nil && window.firstResponder === textField.currentEditor()
        if !alreadyEditing {
            window.makeFirstResponder(textField)
        }

        if selectAll && !alreadyEditing && !textField.stringValue.isEmpty {
            textField.currentEditor()?.selectAll(nil)
        }
    }

    private static func collectEditableTextFields(in root: NSView) -> [NSTextField] {
        var result: [NSTextField] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let textField = view as? NSTextField,
               textField.isEditable,
               textField.isEnabled,
               !textField.isHiddenOrHasHiddenAncestor {
                result.append(textField)
                return
            }
            for subview in view.subviews {
                visit(subview)
            }
        }
        visit(root)
        return result
    }

    private static func matchCandidate(
        _ candidates: [NSTextField],
        for anchor: NSView,
        in container: NSView
    ) -> NSTextField? {
        guard !anchor.bounds.isEmpty else {
            return candidates.count == 1 ? candidates[0] : nil
        }
        let anchorRect = anchor.convert(anchor.bounds, to: container).insetBy(dx: -2, dy: -2)
        if let centered = candidates.first(where: { candidate in
            let rect = candidate.convert(candidate.bounds, to: container)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            return anchorRect.contains(center)
        }) {
            return centered
        }
        return candidates.first(where: { candidate in
            let rect = candidate.convert(candidate.bounds, to: container)
            return anchorRect.intersects(rect)
        })
    }
}

private struct PurahExternalAutoFocusRepresentable: NSViewRepresentable {
    let trigger: Int
    let selectAll: Bool

    func makeNSView(context: Context) -> PurahExternalAutoFocusAnchorNSView {
        PurahExternalAutoFocusAnchorNSView(frame: .zero)
    }

    func updateNSView(_ nsView: PurahExternalAutoFocusAnchorNSView, context: Context) {
        if trigger != nsView.lastTrigger {
            nsView.lastTrigger = trigger
            if trigger != 0 {
                nsView.requestFocus(selectAll: selectAll)
            }
        }
    }

    static func dismantleNSView(_ nsView: PurahExternalAutoFocusAnchorNSView, coordinator: ()) {
        nsView.cancelPendingFocus()
    }
}

public extension View {
    /// Reliably focuses the editable `TextField` inside this container whenever
    /// `trigger` changes to a non-zero value. Never steals focus on hover.
    func purahExternalAutoFocusTextField(trigger: Int, selectAll: Bool = false) -> some View {
        background(
            PurahExternalAutoFocusRepresentable(trigger: trigger, selectAll: selectAll)
                .allowsHitTesting(false)
        )
    }

    /// Convenience overload that focuses the embedded `TextField` whenever
    /// `trigger` transitions to `true`.
    func purahExternalAutoFocusTextField(trigger: Bool, selectAll: Bool = false) -> some View {
        purahExternalAutoFocusTextField(trigger: trigger ? 1 : 0, selectAll: selectAll)
    }
}

/// Zero-dependency two-tap destructive confirmation button for external
/// plugins. The first tap arms a red confirmation pill that auto-disarms after
/// `timeout` (default 3 seconds); a second tap while armed executes `onConfirm`.
public struct PurahExternalTwoTapConfirmButton: View {
    public let systemImage: String
    public let armedSystemImage: String
    public let armedTitle: String
    public let restingHelp: String
    public let armedHelp: String
    public var context: PurahExternalContext?
    public var timeout: Duration
    public var onArm: (() -> Void)?
    public let onConfirm: () -> Void

    @State private var isArmed: Bool = false
    @State private var isHovered: Bool = false
    @State private var disarmTask: Task<Void, Never>?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        systemImage: String = "trash",
        armedSystemImage: String = "trash.fill",
        armedTitle: String = "Confirm",
        restingHelp: String,
        armedHelp: String? = nil,
        context: PurahExternalContext? = nil,
        timeout: Duration = .seconds(3),
        onArm: (() -> Void)? = nil,
        onConfirm: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.armedSystemImage = armedSystemImage
        self.armedTitle = armedTitle
        self.restingHelp = restingHelp
        self.armedHelp = armedHelp ?? "Click again to confirm"
        self.context = context
        self.timeout = timeout
        self.onArm = onArm
        self.onConfirm = onConfirm
    }

    public var body: some View {
        let theme = context?.theme
        let isDark = context?.isDark ?? (colorScheme == .dark)
        let danger = theme?.dangerAccent ?? Color.red
        let secondaryInk = theme?.secondaryInk ?? Color.secondary
        let design = theme?.fontDesign ?? .rounded
        let controlRadius = CGFloat(theme?.controlRadius ?? 6)

        Group {
            if isArmed {
                Button(action: handleTap) {
                    HStack(spacing: 3) {
                        Image(systemName: armedSystemImage)
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(armedTitle)
                            .font(theme?.bodyFont(size: 9.5, weight: .semibold)
                                  ?? .system(size: 9.5, weight: .semibold, design: design))
                            .lineLimit(1)
                    }
                    .foregroundColor(purahContrastInk(on: danger))
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Capsule().fill(danger))
                    .overlay(Capsule().stroke(danger.opacity(0.45), lineWidth: 0.75))
                    .fixedSize()
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(armedHelp)
                .accessibilityLabel(armedHelp)
            } else {
                Button(action: handleTap) {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(isHovered ? danger : secondaryInk)
                        .frame(width: 20, height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(isHovered ? danger.opacity(isDark ? 0.18 : 0.12) : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isHovered = hovering
                }
                .help(restingHelp)
                .accessibilityLabel(restingHelp)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isArmed)
        .onDisappear {
            disarm()
        }
    }

    private func handleTap() {
        if isArmed {
            disarm()
            onConfirm()
        } else {
            isArmed = true
            onArm?()
            disarmTask?.cancel()
            let wait = timeout
            disarmTask = Task { @MainActor in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled else { return }
                isArmed = false
                disarmTask = nil
            }
        }
    }

    private func disarm() {
        disarmTask?.cancel()
        disarmTask = nil
        isArmed = false
    }
}

// MARK: - Open Plugin <-> AI Capability Bridge Models

/// Read-only context snapshot returned by `@_cdecl("purahGetAIContext")`.
public struct PurahExternalAIContextContribution: Codable, Equatable, Sendable {
    public var podId: String
    public var displayTitle: String
    public var summary: String
    public var items: [String]
    public var updatedAt: Date

    public init(
        podId: String,
        displayTitle: String,
        summary: String = "",
        items: [String] = [],
        updatedAt: Date = Date()
    ) {
        self.podId = podId
        self.displayTitle = displayTitle
        self.summary = summary
        self.items = items
        self.updatedAt = updatedAt
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

/// Structured parameter hint for an AI action declared by `@_cdecl("purahGetAIActions")`.
public struct PurahExternalAIActionParameter: Codable, Equatable, Sendable {
    public var name: String
    public var type: String
    public var description: String
    public var required: Bool

    public init(
        name: String,
        type: String = "string",
        description: String = "",
        required: Bool = false
    ) {
        self.name = name
        self.type = type
        self.description = description
        self.required = required
    }
}

/// Declares an assistant action returned by `@_cdecl("purahGetAIActions")`.
public struct PurahExternalAIActionDescriptor: Codable, Equatable, Sendable {
    public var actionId: String
    public var podId: String
    public var title: String
    public var description: String
    public var parameters: [PurahExternalAIActionParameter]
    public var parametersHint: String
    public var requiresApproval: Bool

    public init(
        actionId: String,
        podId: String,
        title: String,
        description: String,
        parameters: [PurahExternalAIActionParameter] = [],
        parametersHint: String = "",
        requiresApproval: Bool = true
    ) {
        self.actionId = actionId
        self.podId = podId
        self.title = title
        self.description = description
        self.parameters = parameters
        self.parametersHint = parametersHint
        self.requiresApproval = requiresApproval
    }

    public static func encodeListToCString(_ actions: [PurahExternalAIActionDescriptor]) -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(actions),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

/// Execution outcome returned by `@_cdecl("purahExecuteAIAction")`.
public struct PurahExternalAIActionExecutionResult: Codable, Equatable, Sendable {
    public var succeeded: Bool
    public var message: String

    public init(succeeded: Bool, message: String) {
        self.succeeded = succeeded
        self.message = message
    }

    public static func success(_ message: String) -> PurahExternalAIActionExecutionResult {
        PurahExternalAIActionExecutionResult(succeeded: true, message: message)
    }

    public static func failure(_ message: String) -> PurahExternalAIActionExecutionResult {
        PurahExternalAIActionExecutionResult(succeeded: false, message: message)
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return PurahCStringPool.publishTransient(json)
    }
}

// MARK: - Out-of-Process Declarative UI Tree (`PurahPluginHost`)

/// Typed, recursive declarative UI tree matching Purah's host `PurahDeclarativeNode`
/// JSON wire format for out-of-process Track 2 plugins hosted inside `PurahPluginHost`.
///
/// ### Out-of-Process Declarative `@_cdecl` Entry Points
/// Export at least one of the two render symbols (and optionally the action handler)
/// to run your `.dylib` inside an isolated `PurahPluginHost` child process with zero
/// AppKit/SwiftUI view marshaling:
///
/// ```swift
/// // 1. Unified surface renderer (drawer, steppedDrawer, overview, etc.)
/// @_cdecl("purahRenderDeclarativeTreeJSON")
/// public func purahRenderDeclarativeTreeJSON(
///     contextJSON: UnsafePointer<CChar>,
///     surface: UnsafePointer<CChar>,
///     subItemId: UnsafePointer<CChar>?
/// ) -> UnsafePointer<CChar>? {
///     let node = PurahExternalDeclarativeNode.vstack(children: [
///         .text("Hello from PurahPluginHost", style: .headline)
///     ])
///     return node.toCString()
/// }
///
/// // 2. Simplified composite drawer renderer (fallback when unified hook is omitted)
/// @_cdecl("purahRenderDrawerJSON")
/// public func purahRenderDrawerJSON(
///     contextJSON: UnsafePointer<CChar>
/// ) -> UnsafePointer<CChar>? {
///     PurahExternalDeclarativeNode.section(title: "Status", children: [
///         .keyValue("Mode", value: "Isolated")
///     ]).toCString()
/// }
///
/// // 3. Interactive action callback (button taps, toggles, sliders, textFields, pickers)
/// @_cdecl("purahOnDeclarativeAction")
/// public func purahOnDeclarativeAction(
///     contextJSON: UnsafePointer<CChar>,
///     actionId: UnsafePointer<CChar>,
///     payloadJSON: UnsafePointer<CChar>
/// ) {
///     // Mutate plugin state; Purah re-renders the declarative tree automatically.
/// }
/// ```
public indirect enum PurahExternalDeclarativeNode: Codable, Equatable, Sendable {
    public enum TextStyle: String, Codable, Equatable, Sendable, CaseIterable {
        case title
        case headline
        case body
        case caption
        case mono
        case metric
    }

    public enum ButtonStyle: String, Codable, Equatable, Sendable, CaseIterable {
        case standard
        case accent
        case destructive
        case ghost
    }

    /// Theme-adapted semantic color role resolved through host `PurahSurfaceTokens`.
    public enum Tone: String, Codable, Equatable, Sendable, CaseIterable {
        case accent
        case success
        case warning
        case danger
        case neutral
    }

    public struct BarItem: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var label: String
        public var ratio: Double
        public var isHighlighted: Bool
        public var tone: Tone?
        public var colorHex: String?

        public init(
            id: String,
            label: String,
            ratio: Double,
            isHighlighted: Bool = false,
            tone: Tone? = nil,
            colorHex: String? = nil
        ) {
            self.id = id
            self.label = label
            self.ratio = ratio
            self.isHighlighted = isHighlighted
            self.tone = tone
            self.colorHex = colorHex
        }
    }

    public struct ButtonItem: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var systemIcon: String?
        public var subtitle: String?
        public var style: ButtonStyle?
        public var tone: Tone?
        public var colorHex: String?
        public var help: String?

        public init(
            id: String,
            title: String,
            systemIcon: String? = nil,
            subtitle: String? = nil,
            style: ButtonStyle? = nil,
            tone: Tone? = nil,
            colorHex: String? = nil,
            help: String? = nil
        ) {
            self.id = id
            self.title = title
            self.systemIcon = systemIcon
            self.subtitle = subtitle
            self.style = style
            self.tone = tone
            self.colorHex = colorHex
            self.help = help
        }
    }

    public struct PickerOption: Identifiable, Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var systemIcon: String?

        public init(id: String, title: String, systemIcon: String? = nil) {
            self.id = id
            self.title = title
            self.systemIcon = systemIcon
        }
    }

    case vstack(spacing: Double? = nil, alignment: String? = nil, children: [PurahExternalDeclarativeNode])
    case hstack(spacing: Double? = nil, alignment: String? = nil, children: [PurahExternalDeclarativeNode])
    case card(title: String? = nil, subtitle: String? = nil, children: [PurahExternalDeclarativeNode])
    case text(text: String, style: TextStyle? = nil, tone: Tone? = nil, colorHex: String? = nil, lineLimit: Int? = nil)
    case badge(text: String, tone: Tone? = nil, colorHex: String? = nil)
    case metricRing(
        value: String,
        unit: String? = nil,
        subtitle: String? = nil,
        progress: Double,
        rightTitle: String? = nil,
        rightSubtitle: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case barChart(bars: [BarItem], height: Double? = nil)
    case progressRow(
        title: String,
        subtitle: String? = nil,
        trailing: String? = nil,
        progress: Double,
        tone: Tone? = nil,
        colorHex: String? = nil,
        actionId: String? = nil
    )
    case button(
        id: String,
        title: String,
        systemIcon: String? = nil,
        subtitle: String? = nil,
        style: ButtonStyle? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        help: String? = nil
    )
    case buttonRow(items: [ButtonItem])
    case textField(
        id: String,
        value: String = "",
        placeholder: String? = nil,
        label: String? = nil,
        submitActionId: String? = nil
    )
    case toggle(
        id: String,
        title: String,
        subtitle: String? = nil,
        isOn: Bool,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case slider(
        id: String,
        title: String,
        value: Double,
        min: Double = 0.0,
        max: Double = 1.0,
        step: Double? = nil,
        trailing: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil
    )
    case picker(
        id: String,
        title: String? = nil,
        selectedId: String,
        options: [PickerOption],
        help: String? = nil
    )
    case image(
        systemIcon: String? = nil,
        assetPath: String? = nil,
        width: Double? = nil,
        height: Double? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        accessibilityLabel: String? = nil
    )
    case markdown(
        text: String,
        tone: Tone? = nil,
        colorHex: String? = nil,
        lineLimit: Int? = nil
    )
    case link(
        title: String,
        url: String,
        systemIcon: String? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        help: String? = nil
    )
    case divider
    case spacer(minLength: Double? = nil)

    // MARK: - Convenience Builders

    public static func text(
        _ content: String,
        style: TextStyle? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        lineLimit: Int? = nil
    ) -> PurahExternalDeclarativeNode {
        .text(text: content, style: style, tone: tone, colorHex: colorHex, lineLimit: lineLimit)
    }

    public static func badge(
        _ content: String,
        tone: Tone? = nil,
        colorHex: String? = nil
    ) -> PurahExternalDeclarativeNode {
        .badge(text: content, tone: tone, colorHex: colorHex)
    }

    public static func markdown(
        _ content: String,
        tone: Tone? = nil,
        colorHex: String? = nil,
        lineLimit: Int? = nil
    ) -> PurahExternalDeclarativeNode {
        .markdown(text: content, tone: tone, colorHex: colorHex, lineLimit: lineLimit)
    }

    /// SF Symbol icon rendered through the host `image` declarative node.
    public static func icon(
        _ systemIcon: String,
        size: Double? = nil,
        tone: Tone? = nil,
        colorHex: String? = nil,
        accessibilityLabel: String? = nil
    ) -> PurahExternalDeclarativeNode {
        .image(
            systemIcon: systemIcon,
            assetPath: nil,
            width: size,
            height: size,
            tone: tone,
            colorHex: colorHex,
            accessibilityLabel: accessibilityLabel
        )
    }

    /// Linear progress indicator rendered through the host `progressRow` node.
    public static func progress(
        title: String,
        subtitle: String? = nil,
        trailing: String? = nil,
        value: Double,
        tone: Tone? = nil,
        colorHex: String? = nil,
        actionId: String? = nil
    ) -> PurahExternalDeclarativeNode {
        .progressRow(
            title: title,
            subtitle: subtitle,
            trailing: trailing,
            progress: value,
            tone: tone,
            colorHex: colorHex,
            actionId: actionId
        )
    }

    /// Horizontal key/value summary row composed from valid host `hstack`/`text`/`spacer` nodes.
    public static func keyValue(
        _ key: String,
        value: String,
        valueTone: Tone? = nil,
        valueColorHex: String? = nil
    ) -> PurahExternalDeclarativeNode {
        .hstack(spacing: 6, alignment: "center", children: [
            .text(text: key, style: .caption, tone: .neutral, colorHex: nil, lineLimit: 1),
            .spacer(minLength: 4),
            .text(text: value, style: .mono, tone: valueTone, colorHex: valueColorHex, lineLimit: 1)
        ])
    }

    /// Titled section container rendered through the host `card` node.
    public static func section(
        title: String,
        subtitle: String? = nil,
        children: [PurahExternalDeclarativeNode]
    ) -> PurahExternalDeclarativeNode {
        .card(title: title, subtitle: subtitle, children: children)
    }

    /// Centered empty-state placeholder composed from valid host `card`/`vstack`/`image`/`text` nodes.
    public static func emptyState(
        title: String,
        subtitle: String? = nil,
        systemIcon: String = "tray"
    ) -> PurahExternalDeclarativeNode {
        var content: [PurahExternalDeclarativeNode] = [
            .icon(systemIcon, size: 18, tone: .neutral, accessibilityLabel: title),
            .text(text: title, style: .headline, tone: nil, colorHex: nil, lineLimit: 1)
        ]
        if let subtitle, !subtitle.isEmpty {
            content.append(.text(text: subtitle, style: .caption, tone: .neutral, colorHex: nil, lineLimit: 2))
        }
        return .card(
            title: nil,
            subtitle: nil,
            children: [.vstack(spacing: 5, alignment: "center", children: content)]
        )
    }

    // MARK: - Serialization

    public func toJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func toCString() -> UnsafePointer<CChar>? {
        guard let json = toJSONString() else { return nil }
        return PurahCStringPool.publishTransient(json)
    }

    // MARK: - Codable (Flat `"type"` Discriminator Matching Host `PurahDeclarativeNode`)

    private enum NodeType: String, Codable {
        case vstack
        case hstack
        case card
        case text
        case badge
        case metricRing
        case barChart
        case progressRow
        case button
        case buttonRow
        case textField
        case toggle
        case slider
        case picker
        case image
        case markdown
        case link
        case divider
        case spacer
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case spacing
        case alignment
        case children
        case title
        case subtitle
        case text
        case style
        case tone
        case colorHex
        case lineLimit
        case value
        case unit
        case progress
        case rightTitle
        case rightSubtitle
        case bars
        case height
        case trailing
        case actionId
        case id
        case systemIcon
        case help
        case items
        case minLength
        case placeholder
        case label
        case submitActionId
        case isOn
        case min
        case max
        case step
        case selectedId
        case options
        case assetPath
        case width
        case accessibilityLabel
        case url
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let typeString = try container.decode(String.self, forKey: .type)
        guard let kind = NodeType(rawValue: typeString) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown PurahExternalDeclarativeNode type '\(typeString)'"
            )
        }

        switch kind {
        case .vstack:
            self = .vstack(
                spacing: try container.decodeIfPresent(Double.self, forKey: .spacing),
                alignment: try container.decodeIfPresent(String.self, forKey: .alignment),
                children: try container.decodeIfPresent([PurahExternalDeclarativeNode].self, forKey: .children) ?? []
            )
        case .hstack:
            self = .hstack(
                spacing: try container.decodeIfPresent(Double.self, forKey: .spacing),
                alignment: try container.decodeIfPresent(String.self, forKey: .alignment),
                children: try container.decodeIfPresent([PurahExternalDeclarativeNode].self, forKey: .children) ?? []
            )
        case .card:
            self = .card(
                title: try container.decodeIfPresent(String.self, forKey: .title),
                subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
                children: try container.decodeIfPresent([PurahExternalDeclarativeNode].self, forKey: .children) ?? []
            )
        case .text:
            self = .text(
                text: try container.decode(String.self, forKey: .text),
                style: try container.decodeIfPresent(TextStyle.self, forKey: .style),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                lineLimit: try container.decodeIfPresent(Int.self, forKey: .lineLimit)
            )
        case .badge:
            self = .badge(
                text: try container.decode(String.self, forKey: .text),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex)
            )
        case .metricRing:
            self = .metricRing(
                value: try container.decode(String.self, forKey: .value),
                unit: try container.decodeIfPresent(String.self, forKey: .unit),
                subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
                progress: try container.decode(Double.self, forKey: .progress),
                rightTitle: try container.decodeIfPresent(String.self, forKey: .rightTitle),
                rightSubtitle: try container.decodeIfPresent(String.self, forKey: .rightSubtitle),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex)
            )
        case .barChart:
            self = .barChart(
                bars: try container.decode([BarItem].self, forKey: .bars),
                height: try container.decodeIfPresent(Double.self, forKey: .height)
            )
        case .progressRow:
            self = .progressRow(
                title: try container.decode(String.self, forKey: .title),
                subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
                trailing: try container.decodeIfPresent(String.self, forKey: .trailing),
                progress: try container.decode(Double.self, forKey: .progress),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                actionId: try container.decodeIfPresent(String.self, forKey: .actionId)
            )
        case .button:
            self = .button(
                id: try container.decode(String.self, forKey: .id),
                title: try container.decode(String.self, forKey: .title),
                systemIcon: try container.decodeIfPresent(String.self, forKey: .systemIcon),
                subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
                style: try container.decodeIfPresent(ButtonStyle.self, forKey: .style),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                help: try container.decodeIfPresent(String.self, forKey: .help)
            )
        case .buttonRow:
            self = .buttonRow(items: try container.decode([ButtonItem].self, forKey: .items))
        case .textField:
            self = .textField(
                id: try container.decode(String.self, forKey: .id),
                value: try container.decodeIfPresent(String.self, forKey: .value) ?? "",
                placeholder: try container.decodeIfPresent(String.self, forKey: .placeholder),
                label: try container.decodeIfPresent(String.self, forKey: .label),
                submitActionId: try container.decodeIfPresent(String.self, forKey: .submitActionId)
            )
        case .toggle:
            self = .toggle(
                id: try container.decode(String.self, forKey: .id),
                title: try container.decode(String.self, forKey: .title),
                subtitle: try container.decodeIfPresent(String.self, forKey: .subtitle),
                isOn: try container.decode(Bool.self, forKey: .isOn),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex)
            )
        case .slider:
            self = .slider(
                id: try container.decode(String.self, forKey: .id),
                title: try container.decode(String.self, forKey: .title),
                value: try container.decode(Double.self, forKey: .value),
                min: try container.decodeIfPresent(Double.self, forKey: .min) ?? 0.0,
                max: try container.decodeIfPresent(Double.self, forKey: .max) ?? 1.0,
                step: try container.decodeIfPresent(Double.self, forKey: .step),
                trailing: try container.decodeIfPresent(String.self, forKey: .trailing),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex)
            )
        case .picker:
            self = .picker(
                id: try container.decode(String.self, forKey: .id),
                title: try container.decodeIfPresent(String.self, forKey: .title),
                selectedId: try container.decode(String.self, forKey: .selectedId),
                options: try container.decode([PickerOption].self, forKey: .options),
                help: try container.decodeIfPresent(String.self, forKey: .help)
            )
        case .image:
            self = .image(
                systemIcon: try container.decodeIfPresent(String.self, forKey: .systemIcon),
                assetPath: try container.decodeIfPresent(String.self, forKey: .assetPath),
                width: try container.decodeIfPresent(Double.self, forKey: .width),
                height: try container.decodeIfPresent(Double.self, forKey: .height),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                accessibilityLabel: try container.decodeIfPresent(String.self, forKey: .accessibilityLabel)
            )
        case .markdown:
            self = .markdown(
                text: try container.decode(String.self, forKey: .text),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                lineLimit: try container.decodeIfPresent(Int.self, forKey: .lineLimit)
            )
        case .link:
            self = .link(
                title: try container.decode(String.self, forKey: .title),
                url: try container.decode(String.self, forKey: .url),
                systemIcon: try container.decodeIfPresent(String.self, forKey: .systemIcon),
                tone: try container.decodeIfPresent(Tone.self, forKey: .tone),
                colorHex: try container.decodeIfPresent(String.self, forKey: .colorHex),
                help: try container.decodeIfPresent(String.self, forKey: .help)
            )
        case .divider:
            self = .divider
        case .spacer:
            self = .spacer(minLength: try container.decodeIfPresent(Double.self, forKey: .minLength))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .vstack(let spacing, let alignment, let children):
            try container.encode(NodeType.vstack.rawValue, forKey: .type)
            try container.encodeIfPresent(spacing, forKey: .spacing)
            try container.encodeIfPresent(alignment, forKey: .alignment)
            try container.encode(children, forKey: .children)
        case .hstack(let spacing, let alignment, let children):
            try container.encode(NodeType.hstack.rawValue, forKey: .type)
            try container.encodeIfPresent(spacing, forKey: .spacing)
            try container.encodeIfPresent(alignment, forKey: .alignment)
            try container.encode(children, forKey: .children)
        case .card(let title, let subtitle, let children):
            try container.encode(NodeType.card.rawValue, forKey: .type)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(children, forKey: .children)
        case .text(let text, let style, let tone, let colorHex, let lineLimit):
            try container.encode(NodeType.text.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(style, forKey: .style)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(lineLimit, forKey: .lineLimit)
        case .badge(let text, let tone, let colorHex):
            try container.encode(NodeType.badge.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
        case .metricRing(let value, let unit, let subtitle, let progress, let rightTitle, let rightSubtitle, let tone, let colorHex):
            try container.encode(NodeType.metricRing.rawValue, forKey: .type)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(unit, forKey: .unit)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(progress, forKey: .progress)
            try container.encodeIfPresent(rightTitle, forKey: .rightTitle)
            try container.encodeIfPresent(rightSubtitle, forKey: .rightSubtitle)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
        case .barChart(let bars, let height):
            try container.encode(NodeType.barChart.rawValue, forKey: .type)
            try container.encode(bars, forKey: .bars)
            try container.encodeIfPresent(height, forKey: .height)
        case .progressRow(let title, let subtitle, let trailing, let progress, let tone, let colorHex, let actionId):
            try container.encode(NodeType.progressRow.rawValue, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encodeIfPresent(trailing, forKey: .trailing)
            try container.encode(progress, forKey: .progress)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(actionId, forKey: .actionId)
        case .button(let id, let title, let systemIcon, let subtitle, let style, let tone, let colorHex, let help):
            try container.encode(NodeType.button.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encodeIfPresent(style, forKey: .style)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(help, forKey: .help)
        case .buttonRow(let items):
            try container.encode(NodeType.buttonRow.rawValue, forKey: .type)
            try container.encode(items, forKey: .items)
        case .textField(let id, let value, let placeholder, let label, let submitActionId):
            try container.encode(NodeType.textField.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(placeholder, forKey: .placeholder)
            try container.encodeIfPresent(label, forKey: .label)
            try container.encodeIfPresent(submitActionId, forKey: .submitActionId)
        case .toggle(let id, let title, let subtitle, let isOn, let tone, let colorHex):
            try container.encode(NodeType.toggle.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encodeIfPresent(subtitle, forKey: .subtitle)
            try container.encode(isOn, forKey: .isOn)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
        case .slider(let id, let title, let value, let minVal, let maxVal, let step, let trailing, let tone, let colorHex):
            try container.encode(NodeType.slider.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encode(value, forKey: .value)
            try container.encode(minVal, forKey: .min)
            try container.encode(maxVal, forKey: .max)
            try container.encodeIfPresent(step, forKey: .step)
            try container.encodeIfPresent(trailing, forKey: .trailing)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
        case .picker(let id, let title, let selectedId, let options, let help):
            try container.encode(NodeType.picker.rawValue, forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encodeIfPresent(title, forKey: .title)
            try container.encode(selectedId, forKey: .selectedId)
            try container.encode(options, forKey: .options)
            try container.encodeIfPresent(help, forKey: .help)
        case .image(let systemIcon, let assetPath, let width, let height, let tone, let colorHex, let accessibilityLabel):
            try container.encode(NodeType.image.rawValue, forKey: .type)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(assetPath, forKey: .assetPath)
            try container.encodeIfPresent(width, forKey: .width)
            try container.encodeIfPresent(height, forKey: .height)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(accessibilityLabel, forKey: .accessibilityLabel)
        case .markdown(let text, let tone, let colorHex, let lineLimit):
            try container.encode(NodeType.markdown.rawValue, forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(lineLimit, forKey: .lineLimit)
        case .link(let title, let url, let systemIcon, let tone, let colorHex, let help):
            try container.encode(NodeType.link.rawValue, forKey: .type)
            try container.encode(title, forKey: .title)
            try container.encode(url, forKey: .url)
            try container.encodeIfPresent(systemIcon, forKey: .systemIcon)
            try container.encodeIfPresent(tone, forKey: .tone)
            try container.encodeIfPresent(colorHex, forKey: .colorHex)
            try container.encodeIfPresent(help, forKey: .help)
        case .divider:
            try container.encode(NodeType.divider.rawValue, forKey: .type)
        case .spacer(let minLength):
            try container.encode(NodeType.spacer.rawValue, forKey: .type)
            try container.encodeIfPresent(minLength, forKey: .minLength)
        }
    }
}

// MARK: - Hex Color Support
public extension Color {
    init(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard [3, 6, 8].contains(cleaned.count),
              cleaned.allSatisfy(\.isHexDigit),
              let value = UInt64(cleaned, radix: 16) else {
            self.init(.sRGB, red: 0, green: 245.0 / 255.0, blue: 212.0 / 255.0, opacity: 1.0)
            return
        }
        switch cleaned.count {
        case 3:
            let r = Double((value >> 8) & 0xF) * 17.0 / 255.0
            let g = Double((value >> 4) & 0xF) * 17.0 / 255.0
            let b = Double(value & 0xF) * 17.0 / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
        default:
            self.init(.sRGB, red: 0, green: 245.0 / 255.0, blue: 212.0 / 255.0, opacity: 1.0)
        }
    }
}

