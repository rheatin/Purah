// Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExternalPluginSDK.swift
import SwiftUI
import AppKit
import Foundation

// MARK: - Context Payload
public struct PurahExternalThemeTokens: Codable, Equatable, Sendable {
    public let themeId: String
    /// `"liquidGlass" | "frostedTonal" | "mattePaper" | "slateNeon" | "neumorphicSoft"`
    public let materialPreset: String
    /// `"refractiveDoubleRim" | "razorHairline" | "bevelTactile" | "runeAccent" | "neumorphicExtruded"`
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
    /// `"none" | "anodizedMetal" | "cottonPaper" | "etchedSlate" | "ceramicMatte"`
    public let grainKind: String?
    public let grainIntensity: Double?
    public let topLightSheenStrength: Double?
    public let elevatedSpecularStrength: Double?
    public let elevatedBottomShadowStrength: Double?
    public let recessedInnerShadowStrength: Double?
    /// `"glassSheath" | "machinedMetal" | "etchedRunes" | "paperBookmark" | "moldedSilicone"`
    public let railFinish: String?
    public let specularBorderHex: String?
    public let specularBorderOpacity: Double?
    public let controlElevatedFillHex: String?
    public let controlElevatedFillOpacity: Double?

    public var isNeumorphic: Bool {
        borderStyle == "neumorphicExtruded" || materialPreset == "neumorphicSoft"
    }

    public func neumorphicLightShadowColor(isDark: Bool) -> Color {
        isDark
            ? Color.white.opacity(0.065 + 0.055 * resolvedElevatedSpecularStrength)
            : Color.white.opacity(0.75 + 0.20 * resolvedElevatedSpecularStrength)
    }

    public func neumorphicDarkShadowColor(isDark: Bool) -> Color {
        isDark
            ? Color.black.opacity(0.55 + 0.25 * resolvedElevatedBottomShadowStrength)
            : Color(hex: "#B5BDCB").opacity(0.52 + 0.28 * resolvedElevatedBottomShadowStrength)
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
}

public struct PurahExternalContext: Codable, Sendable {
    public let pluginId: String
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

    public init(
        pluginId: String,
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
        theme: PurahExternalThemeTokens? = nil
    ) {
        self.pluginId = pluginId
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
    }

    enum CodingKeys: String, CodingKey {
        case pluginId, edge, railWidth, slotHeight, drawerWidth
        case isExpanded, isPinned, isDark, accentColorHex, storageDirectoryPath
        case visibleSubItemIds, isDecomposed, paletteStyle, primaryAccentHex, borderColorHex
        case grantedPermissions, theme
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pluginId = try c.decode(String.self, forKey: .pluginId)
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

    public func expand(pluginId: String) {
        invoke(pluginId: pluginId, action: "expand", payload: nil)
    }

    public func dismiss(pluginId: String) {
        invoke(pluginId: pluginId, action: "dismiss", payload: nil)
    }

    public func togglePin(pluginId: String) {
        invoke(pluginId: pluginId, action: "togglePin", payload: nil)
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
        return (json as NSString).utf8String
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
        return (json as NSString).utf8String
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
        return (json as NSString).utf8String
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
        return (json as NSString).utf8String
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
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                        .foregroundColor(theme?.primaryInk ?? .primary)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 9.5))
                            .foregroundColor(theme?.secondaryInk ?? .secondary)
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
    @Binding public var isOn: Bool

    public init(title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self._isOn = isOn
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundColor(.primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }
}

public struct PurahExternalSettingPillPickerRow<T: Hashable>: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    public let options: [T]
    @Binding public var selection: T
    public let titleForOption: (T) -> String

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        options: [T],
        selection: Binding<T>,
        titleForOption: @escaping (T) -> String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self.options = options
        self._selection = selection
        self.titleForOption = titleForOption
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(.primary)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.accentColor)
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
                                .font(.system(size: 10, weight: isSelected ? .bold : .medium, design: .rounded))
                                .foregroundColor(isSelected ? .white : .primary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.04))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(isSelected ? Color.accentColor : Color.primary.opacity(0.12), lineWidth: isSelected ? 1.2 : 0.6)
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
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public var step: Double
    public let valueBadgeText: String

    public init(
        title: String,
        subtitle: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1.0,
        valueBadgeText: String
    ) {
        self.title = title
        self.subtitle = subtitle
        self._value = value
        self.range = range
        self.step = step
        self.valueBadgeText = valueBadgeText
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium, design: .rounded))
                        .foregroundColor(.primary)

                    if let sub = subtitle {
                        Text(sub)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Text(valueBadgeText)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color.accentColor.opacity(0.12))
                    .cornerRadius(5)
            }

            Slider(value: $value, in: range, step: step)
                .accessibilityLabel(title)
        }
    }
}

public struct PurahExternalSettingStepperRow: View {
    public let title: String
    public var subtitle: String?
    public var badgeText: String?
    @Binding public var value: Double
    public let range: ClosedRange<Double>
    public let step: Double

    public init(
        title: String,
        subtitle: String? = nil,
        badgeText: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1.0
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badgeText = badgeText
        self._value = value
        self.range = range
        self.step = step
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundColor(.primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if let badge = badgeText, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.accentColor)
                }

                Stepper("", value: $value, in: range, step: step)
                    .labelsHidden()
                    .controlSize(.small)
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
    public let action: () -> Void

    public init(
        title: String,
        subtitle: String? = nil,
        buttonTitle: String,
        systemIcon: String? = nil,
        role: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.buttonTitle = buttonTitle
        self.systemIcon = systemIcon
        self.role = role
        self.action = action
    }

    public var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .foregroundColor(.primary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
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
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(role == "destructive" ? Color.red.opacity(0.15) : (role == "accent" ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06)))
                )
                .foregroundColor(role == "destructive" ? Color.red : (role == "accent" ? Color.accentColor : .primary))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(role == "destructive" ? Color.red.opacity(0.4) : (role == "accent" ? Color.accentColor.opacity(0.4) : Color.primary.opacity(0.15)), lineWidth: 0.8)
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
        return (json as NSString).utf8String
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
        return (json as NSString).utf8String
    }
}

// MARK: - Tactile Surface Primitives (C-ABI v2)

private struct PurahExternalNeumorphicInnerPillowOverlay<S: InsettableShape>: View {
    let shape: S
    let isDark: Bool
    let lightColor: Color
    let darkColor: Color
    var isPressed: Bool = false

    var body: some View {
        ZStack {
            if isPressed {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: [
                            .init(color: darkColor.opacity(isDark ? 0.72 : 0.48), location: 0.0),
                            .init(color: darkColor.opacity(isDark ? 0.22 : 0.14), location: 0.45),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 5.0)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            darkColor.opacity(isDark ? 0.58 : 0.38),
                            darkColor.opacity(isDark ? 0.16 : 0.10),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 5.0)
                    Spacer(minLength: 0)
                }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            lightColor.opacity(isDark ? 0.10 : 0.24),
                            lightColor.opacity(isDark ? 0.30 : 0.68)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 4.0)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            lightColor.opacity(isDark ? 0.08 : 0.18),
                            lightColor.opacity(isDark ? 0.24 : 0.55)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 4.0)
                }
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            darkColor.opacity(isDark ? 0.78 : 0.50),
                            Color.clear,
                            lightColor.opacity(isDark ? 0.38 : 0.72)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
            } else {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: [
                            .init(color: lightColor.opacity(isDark ? 0.42 : 0.78), location: 0.0),
                            .init(color: lightColor.opacity(isDark ? 0.12 : 0.25), location: 0.45),
                            .init(color: Color.clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 7.0)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            lightColor.opacity(isDark ? 0.32 : 0.65),
                            lightColor.opacity(isDark ? 0.09 : 0.18),
                            Color.clear
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 7.0)
                    Spacer(minLength: 0)
                }
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            darkColor.opacity(isDark ? 0.16 : 0.10),
                            darkColor.opacity(isDark ? 0.55 : 0.36)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 7.0)
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    LinearGradient(
                        colors: [
                            Color.clear,
                            darkColor.opacity(isDark ? 0.12 : 0.08),
                            darkColor.opacity(isDark ? 0.42 : 0.28)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 7.0)
                }
                LinearGradient(
                    colors: [
                        lightColor.opacity(isDark ? 0.09 : 0.22),
                        Color.clear,
                        darkColor.opacity(isDark ? 0.08 : 0.06)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            lightColor.opacity(isDark ? 0.55 : 0.85),
                            Color.clear,
                            darkColor.opacity(isDark ? 0.65 : 0.45)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
            }
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

private struct PurahExternalNeumorphicSeatedShadowBackground<S: Shape>: View {
    let shape: S
    let baseFill: Color
    let isDark: Bool
    let lightColor: Color
    let darkColor: Color
    var isHovered: Bool = false
    var isPressed: Bool = false

    var body: some View {
        ZStack {
            if isPressed {
                shape.fill(baseFill)
            } else {
                shape
                    .fill(baseFill)
                    .shadow(
                        color: lightColor.opacity(isDark ? 0.26 : 0.58),
                        radius: isHovered ? 2.0 : 1.5,
                        x: -0.9,
                        y: -0.9
                    )
                shape
                    .fill(baseFill)
                    .shadow(
                        color: darkColor.opacity(isDark ? 0.55 : 0.36),
                        radius: isHovered ? 2.4 : 1.8,
                        x: 1.1,
                        y: 1.4
                    )
            }
        }
        .allowsHitTesting(false)
    }
}

/// Theme-aware elevated card container for external plugin views.
/// Consumes ABI v2 `topLightSheenStrength`, `elevatedSpecularStrength`,
/// `elevatedBottomShadowStrength`, `specularBorderHex`, and `hairlineBorder`.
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
        let hairline = theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.14 : 0.10)
        let specular = theme?.specularBorder ?? Color.white.opacity(isDark ? 0.14 : 0.65)
        let sheen = theme?.resolvedTopLightSheenStrength ?? 0.35
        let specStrength = theme?.resolvedElevatedSpecularStrength ?? 0.45
        let shadowStrength = theme?.resolvedElevatedBottomShadowStrength ?? 0.45
        let borderW = CGFloat(theme?.borderWidth ?? 0.85)
        let isNeumorphic = theme?.isNeumorphic ?? false
        let neuLight = theme?.neumorphicLightShadowColor(isDark: isDark) ?? Color.clear
        let neuDark = theme?.neumorphicDarkShadowColor(isDark: isDark) ?? Color.clear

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
                    if isNeumorphic {
                        PurahExternalNeumorphicInnerPillowOverlay(
                            shape: shape,
                            isDark: isDark,
                            lightColor: neuLight,
                            darkColor: neuDark,
                            isPressed: false
                        )
                    } else {
                        if specStrength > 0.05 {
                            shape
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [specular, Color.clear],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.9
                                )
                                .padding(0.4)
                        }
                        shape.strokeBorder(hairline, lineWidth: borderW)
                    }
                }
                .allowsHitTesting(false)
            )
            .background {
                if isNeumorphic {
                    PurahExternalNeumorphicSeatedShadowBackground(
                        shape: shape,
                        baseFill: fill,
                        isDark: isDark,
                        lightColor: neuLight,
                        darkColor: neuDark,
                        isHovered: false,
                        isPressed: false
                    )
                }
            }
            .shadow(
                color: isNeumorphic ? .clear : Color.black.opacity((isDark ? 0.28 : 0.09) * shadowStrength),
                radius: isNeumorphic ? 0 : 2.5,
                x: 0,
                y: isNeumorphic ? 0 : 1
            )
    }
}

/// Physical recessed/sunken well container for external plugin search fields
/// and inputs, mirroring `PurahRecessedWell` in the host SDK.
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
        let interiorFill: Color = {
            if isDark {
                return theme?.surface0Hex != nil
                    ? Color(hex: theme!.surface0Hex).opacity(0.92)
                    : Color.black.opacity(0.28)
            }
            return Color(hex: theme?.controlFillHex ?? "#DFE2E6").opacity(0.92)
        }()
        let recess = theme?.resolvedRecessedInnerShadowStrength ?? 0.45
        let accent = theme?.primaryAccent ?? Color.accentColor
        let specular = theme?.specularBorder ?? Color.white.opacity(isDark ? 0.16 : 0.72)
        let hairline = theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.16 : 0.14)
        let isNeumorphic = theme?.isNeumorphic ?? false
        let neuLight = theme?.neumorphicLightShadowColor(isDark: isDark) ?? Color.clear
        let neuDark = theme?.neumorphicDarkShadowColor(isDark: isDark) ?? Color.clear

        content()
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    shape.fill(interiorFill)
                    if !isDark && !isNeumorphic {
                        shape.fill(Color.black.opacity(0.035))
                    }
                    if isNeumorphic {
                        VStack(spacing: 0) {
                            LinearGradient(
                                colors: [neuDark.opacity(0.85), Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 3.5)
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 0) {
                            LinearGradient(
                                colors: [neuDark.opacity(0.75), Color.clear],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 3.5)
                            Spacer(minLength: 0)
                        }
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(
                                colors: [Color.clear, neuLight.opacity(0.82)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 3.0)
                        }
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            LinearGradient(
                                colors: [Color.clear, neuLight.opacity(0.72)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 3.0)
                        }
                    } else if recess > 0.01 {
                        LinearGradient(
                            stops: [
                                .init(color: Color.black.opacity((isDark ? 0.50 : 0.24) * recess), location: 0.0),
                                .init(color: Color.black.opacity((isDark ? 0.18 : 0.09) * recess), location: 0.30),
                                .init(color: Color.clear, location: 0.65)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .clipShape(shape)
                    }
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            )
            .clipShape(shape)
            .overlay(
                ZStack {
                    if isNeumorphic {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [neuDark.opacity(0.70), Color.clear, neuLight.opacity(0.85)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.8
                            )
                            .padding(0.4)
                    } else if recess > 0.01 {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity((isDark ? 0.42 : 0.22) * recess),
                                        Color.clear
                                    ],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.4)
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [Color.clear, Color.clear, specular.opacity(recess)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.4)
                    }
                    if theme?.borderStyle == "runeAccent" {
                        shape
                            .strokeBorder(accent.opacity(isDark ? 0.28 : 0.22), lineWidth: 0.95)
                            .padding(1.1)
                    }
                    shape.strokeBorder(
                        isFocused ? accent.opacity(0.68) : hairline,
                        lineWidth: isFocused ? 1.15 : 0.85
                    )
                }
                .allowsHitTesting(false)
            )
    }
}

/// Tactile keycap button for external plugins matching host keycap highlights
/// and press depression.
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
        let theme = context?.theme
        let isDark = context?.isDark ?? fallbackIsDark
        let radius = CGFloat(theme?.controlRadius ?? 6)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let fill = theme?.controlElevatedFill ?? Color.primary.opacity(isDark ? 0.14 : 0.08)
        let specular = theme?.specularBorder ?? Color.white.opacity(isDark ? 0.18 : 0.72)
        let hairline = theme?.hairlineBorder ?? Color.primary.opacity(isDark ? 0.18 : 0.12)
        let shadowStrength = theme?.resolvedElevatedBottomShadowStrength ?? 0.45
        let isPressed = configuration.isPressed
        let isNeumorphic = theme?.isNeumorphic ?? false
        let neuLight = theme?.neumorphicLightShadowColor(isDark: isDark) ?? Color.clear
        let neuDark = theme?.neumorphicDarkShadowColor(isDark: isDark) ?? Color.clear

        configuration.label
            .background(
                ZStack {
                    if isNeumorphic {
                        PurahExternalNeumorphicSeatedShadowBackground(
                            shape: shape,
                            baseFill: fill,
                            isDark: isDark,
                            lightColor: neuLight,
                            darkColor: neuDark,
                            isHovered: false,
                            isPressed: isPressed
                        )
                    } else {
                        shape.fill(fill)
                    }
                }
            )
            .overlay(
                ZStack {
                    if isNeumorphic {
                        PurahExternalNeumorphicInnerPillowOverlay(
                            shape: shape,
                            isDark: isDark,
                            lightColor: neuLight,
                            darkColor: neuDark,
                            isPressed: isPressed
                        )
                    } else {
                        shape
                            .strokeBorder(
                                LinearGradient(
                                    colors: [specular.opacity(isPressed ? 0.2 : 1.0), Color.clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                            .padding(0.4)
                        shape.strokeBorder(hairline, lineWidth: 0.85)
                    }
                }
                .allowsHitTesting(false)
            )
            .shadow(
                color: isNeumorphic
                    ? .clear
                    : Color.black.opacity((isDark ? 0.25 : 0.10) * shadowStrength * (isPressed ? 0.25 : 1.0)),
                radius: isNeumorphic ? 0 : (isPressed ? 0.5 : 1.5),
                x: 0,
                y: isNeumorphic ? 0 : (isPressed ? 0.25 : 1.0)
            )
            .scaleEffect(isPressed ? 0.965 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isPressed)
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

