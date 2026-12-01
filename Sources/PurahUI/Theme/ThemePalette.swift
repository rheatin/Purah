// Sources/PurahUI/Theme/ThemePalette.swift
import SwiftUI
import AppKit
import PurahCore

public extension PurahThemeTypographyStyle {
    var fontDesign: Font.Design {
        switch self {
        case .rounded: return .rounded
        case .sans: return .default
        case .monospaced: return .monospaced
        case .serif: return .serif
        }
    }
}

public extension PurahThemeTypographyStyle {
    var nsFontDesign: NSFontDescriptor.SystemDesign {
        switch self {
        case .rounded: return .rounded
        case .sans: return .default
        case .monospaced: return .monospaced
        case .serif: return .serif
        }
    }
}

public struct ThemePalette: Sendable {
    public let style: AppThemeStyle
    public let primaryAccent: Color
    public let secondaryAccent: Color
    public let background: Color
    public let surfaceBackground: Color
    public let glassBackground: Color
    public let solidDrawerBackground: Color
    public let railBackground: Color
    public let borderColor: Color
    public let highlightBorderColor: Color
    public let warningAccent: Color
    public let dangerAccent: Color
    public let successAccent: Color
    public let useGlow: Bool
    public let useRuneCorners: Bool
    public let cornerRadius: CGFloat
    public let fontTitle: Font
    public let fontMono: Font

    @MainActor
    public func podColor(for podId: String, store: PurahWorkspaceStore? = nil) -> Color {
        let themeManager = ThemeManager.shared
        let isDark: Bool
        switch themeManager.activeThemePack.fixedAppearanceMode {
        case .dark:
            isDark = true
        case .light:
            isDark = false
        case .system, nil:
            isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }

        // Force-monochrome or a monochrome theme pack (e.g. Obsidian Mono)
        // overrides per-pod dynamic telemetry colors for a unified aesthetic.
        if themeManager.packStore.effectivePodAccentPolicy == .monochrome {
            return Color(hex: themeManager.resolvedPodHex(for: podId, store: store, isDark: isDark))
        }

        // 1. Plugin-provided dynamic real-time accent color (e.g. telemetry load color)
        if let dynamicColor = PluginRegistry.shared.catalogPlugin(for: podId)?.dynamicAccentColor(store: store) {
            return dynamicColor
        }

        // 2. ThemePack pod policy and per-pod palette, then custom/default hex.
        return Color(hex: themeManager.resolvedPodHex(for: podId, store: store, isDark: isDark))
    }

    /// Returns a contrast-safe foreground/icon accent for the given appearance.
    /// Dark mode keeps the luminous neon rail palette verbatim; Light mode
    /// automatically deepens high-luminance hues (yellow, mint, cyan, lavender)
    /// so text, badges, and icons achieve crisp readability on frosted light glass.
    @MainActor
    public func podInkColor(for podId: String, store: PurahWorkspaceStore? = nil, colorScheme: ColorScheme) -> Color {
        podColor(for: podId, store: store).adaptiveInk(for: colorScheme)
    }
    /// Semantic surface, border, and elevation tokens tuned per color scheme.
    @MainActor
    public static func surfaceTokens(for colorScheme: ColorScheme) -> PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    @MainActor
    public static func palette(
        for style: AppThemeStyle = .native,
        themePack: PurahThemePack? = nil
    ) -> ThemePalette {
        let pack = themePack ?? BuiltInThemePacks.liquidNative
        let light = pack.resolvedVariant(forDark: false)
        let dark = pack.resolvedVariant(forDark: true)
        let resolvedAppearance: ColorScheme
        switch pack.fixedAppearanceMode {
        case .dark:
            resolvedAppearance = .dark
        case .light:
            resolvedAppearance = .light
        case .system, nil:
            resolvedAppearance = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? .dark
                : .light
        }

        func dynamicColor(
            lightHex: String,
            lightOpacity: Double = 1,
            darkHex: String,
            darkOpacity: Double = 1
        ) -> Color {
            Color(nsColor: NSColor(name: nil) { appearance in
                let isDark: Bool
                switch pack.fixedAppearanceMode {
                case .dark:
                    isDark = true
                case .light:
                    isDark = false
                case .system, nil:
                    isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                }
                let hex = isDark ? darkHex : lightHex
                let opacity = isDark ? darkOpacity : lightOpacity
                let components = HexColor.parse(hex)
                    ?? HexColor.Components(red: 0, green: 0, blue: 0, alpha: 1)
                return NSColor(
                    srgbRed: components.red,
                    green: components.green,
                    blue: components.blue,
                    alpha: components.alpha * opacity
                )
            })
        }

        if pack.id == ThemePackStore.liquidNativeId {
            return ThemePalette(
                style: .native,
                primaryAccent: Color.accentColor,
                secondaryAccent: Color.secondary,
                background: Color(nsColor: .windowBackgroundColor),
                surfaceBackground: Color(nsColor: .controlBackgroundColor),
                glassBackground: Color(nsColor: .windowBackgroundColor).opacity(0.85),
                solidDrawerBackground: Color(nsColor: .windowBackgroundColor).opacity(0.75),
                railBackground: Color(nsColor: .windowBackgroundColor),
                borderColor: Color(nsColor: .separatorColor).opacity(0.6),
                highlightBorderColor: Color.accentColor.opacity(0.8),
                warningAccent: dynamicColor(
                    lightHex: light.warningAccentHex,
                    darkHex: dark.warningAccentHex
                ),
                dangerAccent: dynamicColor(
                    lightHex: light.dangerAccentHex,
                    darkHex: dark.dangerAccentHex
                ),
                successAccent: dynamicColor(
                    lightHex: light.successAccentHex,
                    darkHex: dark.successAccentHex
                ),
                useGlow: light.glowEnabled || dark.glowEnabled,
                useRuneCorners: pack.borderStyle == .runeAccent,
                cornerRadius: CGFloat(pack.geometry.drawerOuterRadius),
                fontTitle: PurahSurfaceTokens(themePack: pack, colorScheme: resolvedAppearance)
                    .displayFont(size: 15, weight: .semibold),
                fontMono: PurahSurfaceTokens(themePack: pack, colorScheme: resolvedAppearance)
                    .monoFont(size: 11, weight: .regular)
            )
        }

        return ThemePalette(
            style: .native,
            primaryAccent: dynamicColor(
                lightHex: light.primaryAccentHex,
                darkHex: dark.primaryAccentHex
            ),
            secondaryAccent: dynamicColor(
                lightHex: light.secondaryInkHex,
                darkHex: dark.secondaryInkHex
            ),
            background: dynamicColor(
                lightHex: light.surface0Hex,
                darkHex: dark.surface0Hex
            ),
            surfaceBackground: dynamicColor(
                lightHex: light.surface1Hex,
                darkHex: dark.surface1Hex
            ),
            glassBackground: dynamicColor(
                lightHex: light.drawerFillHex,
                lightOpacity: light.drawerFillOpacity,
                darkHex: dark.drawerFillHex,
                darkOpacity: dark.drawerFillOpacity
            ),
            solidDrawerBackground: dynamicColor(
                lightHex: light.drawerFillHex,
                lightOpacity: light.drawerFillOpacity,
                darkHex: dark.drawerFillHex,
                darkOpacity: dark.drawerFillOpacity
            ),
            railBackground: dynamicColor(
                lightHex: light.surface0Hex,
                darkHex: dark.surface0Hex
            ),
            borderColor: dynamicColor(
                lightHex: light.hairlineBorderHex,
                lightOpacity: light.hairlineBorderOpacity,
                darkHex: dark.hairlineBorderHex,
                darkOpacity: dark.hairlineBorderOpacity
            ),
            highlightBorderColor: dynamicColor(
                lightHex: light.specularBorderHex,
                lightOpacity: light.specularBorderOpacity,
                darkHex: dark.specularBorderHex,
                darkOpacity: dark.specularBorderOpacity
            ),
            warningAccent: dynamicColor(
                lightHex: light.warningAccentHex,
                darkHex: dark.warningAccentHex
            ),
            dangerAccent: dynamicColor(
                lightHex: light.dangerAccentHex,
                darkHex: dark.dangerAccentHex
            ),
            successAccent: dynamicColor(
                lightHex: light.successAccentHex,
                darkHex: dark.successAccentHex
            ),
            useGlow: light.glowEnabled || dark.glowEnabled,
            useRuneCorners: pack.borderStyle == .runeAccent,
            cornerRadius: CGFloat(pack.geometry.drawerOuterRadius),
            fontTitle: PurahSurfaceTokens(themePack: pack, colorScheme: resolvedAppearance)
                .displayFont(size: 15, weight: .semibold),
            fontMono: PurahSurfaceTokens(themePack: pack, colorScheme: resolvedAppearance)
                .monoFont(size: 11, weight: .regular)
        )
    }
}

public extension Color {
    @MainActor
    static func readableTagTint(hex: String) -> Color {
        let isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark {
            return Color(hex: hex)
        }
        return Color(hex: TagTintContrast.adjustedHex(hex: hex, background: TagTintContrast.lightGlassReference))
    }

    func adaptiveInk(for colorScheme: ColorScheme) -> Color {
        guard colorScheme == .light else { return self }
        return LightInkContrastCache.shared.adapted(self)
    }

    init(hex: String) {
        let components = HexColor.parse(hex)
            ?? HexColor.Components(red: 0, green: 245.0 / 255.0, blue: 212.0 / 255.0, alpha: 1.0)
        self.init(
            .sRGB,
            red: components.red,
            green: components.green,
            blue: components.blue,
            opacity: components.alpha
        )
    }

    func toHex() -> String? {
        let nsColor = NSColor(self)
        guard let rgbColor = nsColor.usingColorSpace(.sRGB) else { return nil }
        let red = Self.byte(rgbColor.redComponent)
        let green = Self.byte(rgbColor.greenComponent)
        let blue = Self.byte(rgbColor.blueComponent)
        return "#" + Self.hexBytes[red] + Self.hexBytes[green] + Self.hexBytes[blue]
    }

    private static let hexBytes: [String] = (0...255).map { String(format: "%02X", $0) }

    private static func byte(_ component: CGFloat) -> Int {
        min(255, max(0, Int((component * 255).rounded())))
    }

    var highContrastInk: Color {
        if let srgb = NSColor(self).usingColorSpace(.sRGB) {
            let components = HexColor.Components(
                red: Double(srgb.redComponent),
                green: Double(srgb.greenComponent),
                blue: Double(srgb.blueComponent),
                alpha: Double(srgb.alphaComponent)
            )
            let relativeLuminance = TagTintContrast.relativeLuminance(components)
            if relativeLuminance < 0.18 {
                return .white
            }
        }
        return Self.slateInk
    }

    /// Returns `.white` or `#0D1117` based on whichever achieves higher WCAG relative-luminance contrast
    /// against `self` when used as a solid button or badge fill.
    var contrastingSolidInk: Color {
        guard let srgb = NSColor(self).usingColorSpace(.sRGB) else {
            return .white
        }
        let components = HexColor.Components(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent),
            alpha: Double(srgb.alphaComponent)
        )
        let luminance = TagTintContrast.relativeLuminance(components)
        let whiteContrast = 1.05 / (luminance + 0.05)
        let darkContrast = (luminance + 0.05) / (0.008 + 0.05)
        return whiteContrast >= darkContrast ? .white : Self.solidDarkInk
    }

    static let slateInk = Color(red: 0.059, green: 0.067, blue: 0.102)
    private static let solidDarkInk = Color(hex: "#0D1117")
}

public enum TagTintContrast {
    public static let minimumRatio = 4.6
    public static let lightGlassReference = HexColor.Components(
        red: 0.956,
        green: 0.961,
        blue: 0.973,
        alpha: 1.0
    )

    public static func adjustedHex(
        hex: String,
        background: HexColor.Components
    ) -> String {
        guard let original = HexColor.parse(hex) else { return hex }
        let backgroundLuminance = relativeLuminance(background)
        guard backgroundLuminance >= 0.18 else { return hex }
        guard contrastRatio(foreground: original, background: background) < minimumRatio else {
            return hex
        }

        var candidate = original
        for _ in 0..<80 {
            candidate = HexColor.Components(
                red: candidate.red * 0.92,
                green: candidate.green * 0.92,
                blue: candidate.blue * 0.92,
                alpha: candidate.alpha
            )
            let candidateHex = hexString(candidate)
            if let rounded = HexColor.parse(candidateHex),
               contrastRatio(foreground: rounded, background: background) >= minimumRatio {
                return candidateHex
            }
        }
        return "#000000"
    }

    public static func contrastRatio(
        foreground: HexColor.Components,
        background: HexColor.Components
    ) -> Double {
        let first = relativeLuminance(foreground)
        let second = relativeLuminance(background)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    public static func relativeLuminance(_ color: HexColor.Components) -> Double {
        0.2126 * linear(color.red)
            + 0.7152 * linear(color.green)
            + 0.0722 * linear(color.blue)
    }

    private static func linear(_ component: Double) -> Double {
        component <= 0.04045
            ? component / 12.92
            : pow((component + 0.055) / 1.055, 2.4)
    }

    private static func hexString(_ color: HexColor.Components) -> String {
        let red = byte(color.red)
        let green = byte(color.green)
        let blue = byte(color.blue)
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    private static func byte(_ component: Double) -> Int {
        min(255, max(0, Int((component * 255).rounded())))
    }
}

private final class LightInkContrastCache: @unchecked Sendable {
    static let shared = LightInkContrastCache()
    private let lock = NSLock()
    private var cache: [String: Color] = [:]

    func adapted(_ color: Color) -> Color {
        guard let hex = color.toHex() else { return color }
        lock.lock()
        if let hit = cache[hex] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let adjusted = TagTintContrast.adjustedHex(hex: hex, background: TagTintContrast.lightGlassReference)
        let result = adjusted == hex ? color : Color(hex: adjusted)

        lock.lock()
        cache[hex] = result
        lock.unlock()
        return result
    }
}

public struct PurahSurfaceTokens: Sendable {
    public let colorScheme: ColorScheme
    public let themePack: PurahThemePack
    public let variant: PurahThemeVariant

    public var isDark: Bool { colorScheme == .dark }

    @MainActor
    public init(colorScheme: ColorScheme) {
        self.init(
            themePack: ThemeManager.shared.activeThemePack,
            colorScheme: colorScheme
        )
    }

    public init(themePack: PurahThemePack, colorScheme: ColorScheme) {
        self.themePack = themePack
        let effectiveScheme: ColorScheme
        switch themePack.fixedAppearanceMode {
        case .dark:
            effectiveScheme = .dark
        case .light:
            effectiveScheme = .light
        case .system, nil:
            effectiveScheme = colorScheme
        }
        self.colorScheme = effectiveScheme
        self.variant = themePack.resolvedVariant(forDark: effectiveScheme == .dark)
    }

    public var surface0: Color { Color(hex: variant.surface0Hex) }
    public var surface1: Color { Color(hex: variant.surface1Hex) }
    public var surface2: Color { Color(hex: variant.surface2Hex) }
    public var surface3: Color { Color(hex: variant.surface3Hex) }
    public var surface4: Color { Color(hex: variant.surface4Hex) }
    public var drawerFill: Color { Color(hex: variant.drawerFillHex).opacity(variant.drawerFillOpacity) }
    public var cardFill: Color { Color(hex: variant.cardFillHex).opacity(variant.cardFillOpacity) }
    public var controlFill: Color { Color(hex: variant.controlFillHex).opacity(variant.controlFillOpacity) }
    public var controlElevatedFill: Color {
        Color(hex: variant.controlElevatedFillHex).opacity(variant.controlElevatedFillOpacity)
    }
    public var hairlineBorder: Color {
        Color(hex: variant.hairlineBorderHex).opacity(variant.hairlineBorderOpacity)
    }
    public var innerSpecularBorder: Color {
        Color(hex: variant.specularBorderHex).opacity(variant.specularBorderOpacity)
    }
    public var cardBorder: Color {
        Color(hex: variant.hairlineBorderHex).opacity(variant.hairlineBorderOpacity * 0.72)
    }
    public var primaryAccent: Color { Color(hex: variant.primaryAccentHex) }
    public var warningAccent: Color { Color(hex: variant.warningAccentHex) }
    public var dangerAccent: Color { Color(hex: variant.dangerAccentHex) }
    public var successAccent: Color { Color(hex: variant.successAccentHex) }

    public var hudFill: Color {
        materialPreset == .liquidGlass
            ? (isDark ? Color.black.opacity(0.46) : Color.white.opacity(0.76))
            : surface2.opacity(0.88)
    }

    public var hudStrongFill: Color {
        materialPreset == .liquidGlass
            ? (isDark ? Color.black.opacity(0.64) : Color.white.opacity(0.88))
            : surface3.opacity(0.95)
    }

    public var hudPrimaryInk: Color { Color(hex: variant.primaryInkHex) }
    public var hudSecondaryInk: Color { Color(hex: variant.secondaryInkHex) }
    public var ambientShadow: Color { Color.black.opacity(variant.shadowOpacity) }
    public var contactShadow: Color {
        Color.black.opacity(variant.shadowOpacity * (isDark ? 0.62 : 0.55))
    }
    public var destructiveInk: Color { dangerAccent }
    public var geometry: PurahThemeGeometry { themePack.geometry }
    public var fontDesign: Font.Design { themePack.typographyStyle.fontDesign }
    public var materialPreset: PurahThemeMaterialPreset { themePack.materialPreset }
    public var borderStyle: PurahThemeBorderStyle { themePack.borderStyle }
    public var auroraEnabled: Bool { variant.auroraEnabled }
    public var auroraStrength: Double { variant.auroraStrength }
    public var glowEnabled: Bool { variant.glowEnabled }
    public var glowStrength: Double { variant.glowStrength }

    // MARK: - Surface Physics Tokens (Schema v2)
    public var physics: PurahThemeSurfacePhysics { themePack.physics }
    public var backdropMode: PurahThemeBackdropMode { physics.backdropMode }
    public var topLightSheenStrength: Double { physics.topLightSheenStrength }
    public var grainKind: PurahThemeGrainKind { physics.grainKind }
    public var grainIntensity: Double { physics.grainIntensity }
    public var grainScale: Double { physics.grainScale }
    public var elevatedSpecularStrength: Double { physics.elevatedSpecularStrength }
    public var elevatedBottomShadowStrength: Double { physics.elevatedBottomShadowStrength }
    public var recessedInnerShadowStrength: Double { physics.recessedInnerShadowStrength }
    public var railFinish: PurahThemeRailFinish { physics.railFinish }

    public var elevatedTopCatchlight: Color {
        Color(hex: variant.specularBorderHex)
            .opacity(variant.specularBorderOpacity * (0.25 + 0.75 * elevatedSpecularStrength))
    }

    public var elevatedBottomContactShadow: Color {
        let warmShadow = backdropMode == .opaqueMatte && !isDark
            ? Color(hex: "#524634")
            : Color.black
        let alpha = variant.shadowOpacity * (isDark ? 0.65 : 0.42) * (0.25 + 0.90 * elevatedBottomShadowStrength)
        return warmShadow.opacity(min(max(alpha, 0), 0.78))
    }

    public var recessedWellFill: Color {
        if materialPreset == .liquidGlass {
            return isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.085)
        }
        if isNeumorphic {
            return surface3.opacity(0.96)
        }
        return isDark ? surface0.opacity(0.92) : surface3.opacity(0.94)
    }

    public var isNeumorphic: Bool {
        borderStyle == .neumorphicExtruded || materialPreset == .neumorphicSoft
    }

    public var neumorphicLightShadowColor: Color {
        isDark
            ? Color.white.opacity(0.065 + 0.055 * elevatedSpecularStrength)
            : Color.white.opacity(0.75 + 0.20 * elevatedSpecularStrength)
    }

    public var neumorphicDarkShadowColor: Color {
        isDark
            ? Color.black.opacity(0.55 + 0.25 * elevatedBottomShadowStrength)
            : Color(hex: "#B5BDCB").opacity(0.52 + 0.28 * elevatedBottomShadowStrength)
    }

    public var recessedTopShadowColor: Color {
        let tint = backdropMode == .opaqueMatte && !isDark
            ? Color(hex: "#524634")
            : Color.black
        return tint.opacity((isDark ? 0.52 : 0.25) * recessedInnerShadowStrength)
    }

    public var recessedBottomLipColor: Color {
        Color(hex: variant.specularBorderHex)
            .opacity((isDark ? 0.18 : 0.85) * max(0.25, recessedInnerShadowStrength))
    }

    public var typography: PurahThemeTypography { themePack.typography }
    public var titleTracking: CGFloat { CGFloat(typography.titleTracking) }
    public var labelTracking: CGFloat { CGFloat(typography.labelTracking) }
    public var uppercaseSectionLabels: Bool { typography.uppercaseSectionLabels }

    @MainActor
    public func displayFont(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        PurahFontResolver.resolvedFont(
            preferredFamily: typography.displayFontFamily,
            cjkFamily: typography.cjkFontFamily,
            fallbackDesign: themePack.typographyStyle.fontDesign,
            size: size,
            weight: weight,
            isCJKLocale: isCJKLocale
        )
    }

    @MainActor
    public func bodyFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        PurahFontResolver.resolvedFont(
            preferredFamily: typography.bodyFontFamily,
            cjkFamily: typography.cjkFontFamily,
            fallbackDesign: themePack.typographyStyle.fontDesign,
            size: size,
            weight: weight,
            isCJKLocale: isCJKLocale
        )
    }

    @MainActor
    public func monoFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        PurahFontResolver.resolvedFont(
            preferredFamily: typography.monoFontFamily,
            cjkFamily: nil,
            fallbackDesign: .monospaced,
            size: size,
            weight: weight,
            isCJKLocale: false
        )
    }

    @MainActor
    private var isCJKLocale: Bool {
        LocalizationManager.shared.resolvedLanguage == .chinese
            || LocalizationManager.shared.resolvedLanguage == .traditionalChinese
    }
}
