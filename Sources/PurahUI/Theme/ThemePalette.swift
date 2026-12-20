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
    public let cornerRadius: CGFloat
    public let fontTitle: Font
    public let fontMono: Font

    @MainActor
    public func podColor(for podId: String, store: PurahWorkspaceStore? = nil) -> Color {
        let themeManager = ThemeManager.shared
        let systemScheme: ColorScheme =
            NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let isDark = themeManager.effectiveColorScheme(fallback: systemScheme) == .dark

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
        ThemeManager.shared.surfaceTokens(for: colorScheme)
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

        // `usesSystemSemanticPalette` declares one capability only: the pack
        // wants the macOS accent color as its primary tint. Every surface,
        // border, and ink still comes from the pack's own tokens, so the
        // legacy `palette.*` consumers cannot drift away from the theme.
        let lightTokens = PurahSurfaceTokens(themePack: pack, colorScheme: .light)
        let darkTokens = PurahSurfaceTokens(themePack: pack, colorScheme: .dark)

        func tokenColor(_ keyPath: KeyPath<PurahSurfaceTokens, Color>) -> Color {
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
                let tokens = isDark ? darkTokens : lightTokens
                return NSColor(tokens[keyPath: keyPath])
            })
        }

        if pack.usesSystemSemanticPalette {
            return ThemePalette(
                style: .native,
                primaryAccent: Color.accentColor,
                secondaryAccent: tokenColor(\.hudSecondaryInk),
                background: tokenColor(\.surface0),
                surfaceBackground: tokenColor(\.surface1),
                glassBackground: tokenColor(\.drawerFill),
                solidDrawerBackground: tokenColor(\.surface1),
                railBackground: tokenColor(\.surface0),
                borderColor: tokenColor(\.hairlineBorder),
                highlightBorderColor: Color.accentColor.opacity(0.8),
                warningAccent: tokenColor(\.warningAccent),
                dangerAccent: tokenColor(\.dangerAccent),
                successAccent: tokenColor(\.successAccent),
                useGlow: light.glowEnabled || dark.glowEnabled,
                cornerRadius: CGFloat(pack.geometry.drawerOuterRadius),
                fontTitle: lightTokens.displayFont(size: 15, weight: .semibold),
                fontMono: lightTokens.monoFont(size: 11, weight: .regular)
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
        let systemScheme: ColorScheme =
            NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        let isDark = ThemeManager.shared.effectiveColorScheme(fallback: systemScheme) == .dark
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

    private static let lightGlassLuminance: Double = relativeLuminance(lightGlassReference)

    private static let sRGBByteToLinear: [Double] = (0...255).map { b in
        let c = Double(b) / 255.0
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static let hexDigits: [UInt8] = Array("0123456789ABCDEF".utf8)

    private final class LightGlassCache: @unchecked Sendable {
        static let shared = LightGlassCache()
        private let lock = NSLock()
        private var entries: [String: String] = [:]

        func get(_ hex: String) -> String? {
            lock.lock()
            let hit = entries[hex]
            lock.unlock()
            return hit
        }

        func set(_ value: String, for hex: String) {
            lock.lock()
            if entries.count >= 512 {
                entries.removeAll(keepingCapacity: true)
            }
            entries[hex] = value
            lock.unlock()
        }
    }

    public static func adjustedHex(
        hex: String,
        background: HexColor.Components
    ) -> String {
        let isLightGlass = (background == lightGlassReference)
        if isLightGlass, let cached = LightGlassCache.shared.get(hex) {
            return cached
        }

        guard let original = HexColor.parse(hex) else { return hex }
        let backgroundLuminance = isLightGlass ? lightGlassLuminance : relativeLuminance(background)
        guard backgroundLuminance >= 0.18 else { return hex }

        let origLum = relativeLuminance(original)
        let origRatio = (max(origLum, backgroundLuminance) + 0.05) / (min(origLum, backgroundLuminance) + 0.05)
        guard origRatio < minimumRatio else {
            if isLightGlass { LightGlassCache.shared.set(hex, for: hex) }
            return hex
        }

        var r = original.red
        var g = original.green
        var b = original.blue
        let lut = sRGBByteToLinear
        var result = "#000000"

        for _ in 0..<80 {
            r *= 0.92
            g *= 0.92
            b *= 0.92
            let rb = min(255, max(0, Int((r * 255.0).rounded())))
            let gb = min(255, max(0, Int((g * 255.0).rounded())))
            let bb = min(255, max(0, Int((b * 255.0).rounded())))
            let lum = 0.2126 * lut[rb] + 0.7152 * lut[gb] + 0.0722 * lut[bb]
            let ratio = (max(lum, backgroundLuminance) + 0.05) / (min(lum, backgroundLuminance) + 0.05)
            if ratio >= minimumRatio {
                result = formatHexBytes(rb, gb, bb)
                break
            }
        }

        if isLightGlass {
            LightGlassCache.shared.set(result, for: hex)
        }
        return result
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
        let c = component.isFinite ? min(max(component, 0.0), 1.0) : 0.0
        return c <= 0.04045
            ? c / 12.92
            : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func formatHexBytes(_ red: Int, _ green: Int, _ blue: Int) -> String {
        let d = hexDigits
        let bytes: [UInt8] = [
            0x23,
            d[(red >> 4) & 0xF], d[red & 0xF],
            d[(green >> 4) & 0xF], d[green & 0xF],
            d[(blue >> 4) & 0xF], d[blue & 0xF]
        ]
        return String(decoding: bytes, as: UTF8.self)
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
    private final class Storage: Sendable {
        let colorScheme: ColorScheme
        let themePack: PurahThemePack
        let variant: PurahThemeVariant
        let themeId: String
        let surfaceSpec: PurahThemeSurfaceSpec
        let surface0: Color
        let surface1: Color
        let surface2: Color
        let surface3: Color
        let surface4: Color
        let drawerFill: Color
        let cardFill: Color
        let controlFill: Color
        let controlElevatedFill: Color
        let hairlineBorder: Color
        let innerSpecularBorder: Color
        let cardBorder: Color
        let primaryAccent: Color
        let warningAccent: Color
        let dangerAccent: Color
        let successAccent: Color
        let hudFill: Color
        let hudStrongFill: Color
        let hudPrimaryInk: Color
        let hudSecondaryInk: Color
        let ambientShadow: Color
        let contactShadow: Color
        let destructiveInk: Color
        let elevatedTopCatchlight: Color
        let elevatedBottomContactShadow: Color
        let recessedWellFill: Color
        let recessedTopShadowColor: Color
        let recessedBottomLipColor: Color

        init(themePack: PurahThemePack, colorScheme: ColorScheme) {
            self.themePack = themePack
            self.themeId = themePack.id
            self.surfaceSpec = themePack.resolvedSurfaceSpec()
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

            let isDark = effectiveScheme == .dark
            let elevatedSpecularStrength = themePack.physics.elevatedSpecularStrength
            let elevatedBottomShadowStrength = themePack.physics.elevatedBottomShadowStrength
            let recessedInnerShadowStrength = themePack.physics.recessedInnerShadowStrength

            self.surface0 = Color(hex: variant.surface0Hex)
            self.surface1 = Color(hex: variant.surface1Hex)
            self.surface2 = Color(hex: variant.surface2Hex)
            self.surface3 = Color(hex: variant.surface3Hex)
            self.surface4 = Color(hex: variant.surface4Hex)
            self.drawerFill = Color(hex: variant.drawerFillHex).opacity(variant.drawerFillOpacity)
            self.cardFill = Color(hex: variant.cardFillHex).opacity(variant.cardFillOpacity)
            self.controlFill = Color(hex: variant.controlFillHex).opacity(variant.controlFillOpacity)
            self.controlElevatedFill = Color(hex: variant.controlElevatedFillHex)
                .opacity(variant.controlElevatedFillOpacity)
            self.hairlineBorder = Color(hex: variant.hairlineBorderHex).opacity(variant.hairlineBorderOpacity)
            self.innerSpecularBorder = Color(hex: variant.specularBorderHex)
                .opacity(variant.specularBorderOpacity)
            self.cardBorder = Color(hex: variant.hairlineBorderHex)
                .opacity(variant.hairlineBorderOpacity * 0.72)
            self.primaryAccent = Color(hex: variant.primaryAccentHex)
            self.warningAccent = Color(hex: variant.warningAccentHex)
            self.dangerAccent = Color(hex: variant.dangerAccentHex)
            self.successAccent = Color(hex: variant.successAccentHex)
            self.hudFill = surfaceSpec.hudPillElevated
                ? (isDark ? Color.black.opacity(0.46) : Color.white.opacity(0.76))
                : Color(hex: variant.surface2Hex).opacity(0.88)
            self.hudStrongFill = surfaceSpec.hudPillElevated
                ? (isDark ? Color.black.opacity(0.64) : Color.white.opacity(0.88))
                : Color(hex: variant.surface3Hex).opacity(0.95)
            self.hudPrimaryInk = Color(hex: variant.primaryInkHex)
            self.hudSecondaryInk = Color(hex: variant.secondaryInkHex)
            self.ambientShadow = Color.black.opacity(variant.shadowOpacity)
            self.contactShadow = Color.black.opacity(
                variant.shadowOpacity * (isDark ? 0.62 : 0.55)
            )
            self.destructiveInk = Color(hex: variant.dangerAccentHex)
            self.elevatedTopCatchlight = Color(hex: variant.specularBorderHex)
                .opacity(variant.specularBorderOpacity * (0.25 + 0.75 * elevatedSpecularStrength))

            let warmShadow = surfaceSpec.backdropMode == .opaqueMatte && !isDark
                ? Color(hex: "#524634")
                : Color.black
            let elevatedAlpha = variant.shadowOpacity
                * (isDark ? 0.65 : 0.42)
                * (0.25 + 0.90 * elevatedBottomShadowStrength)
            self.elevatedBottomContactShadow = warmShadow.opacity(min(max(elevatedAlpha, 0), 0.78))

            switch surfaceSpec.recessedFillStyle {
            case .tintedSameSurface:
                self.recessedWellFill = Color(hex: variant.surface3Hex).opacity(0.96)
            case .darkenedCutout:
                if surfaceSpec.backdropMode == .hudGlass {
                    self.recessedWellFill = isDark
                        ? Color.black.opacity(0.28)
                        : Color.black.opacity(0.085)
                } else {
                    self.recessedWellFill = isDark
                        ? Color(hex: variant.surface0Hex).opacity(0.92)
                        : Color(hex: variant.surface3Hex).opacity(0.94)
                }
            }

            let recessedTint = surfaceSpec.backdropMode == .opaqueMatte && !isDark
                ? Color(hex: "#524634")
                : Color.black
            self.recessedTopShadowColor = recessedTint.opacity(
                (isDark ? 0.52 : 0.25) * recessedInnerShadowStrength
            )
            self.recessedBottomLipColor = Color(hex: variant.specularBorderHex)
                .opacity((isDark ? 0.18 : 0.85) * max(0.25, recessedInnerShadowStrength))
        }
    }

    private let storage: Storage

    public var colorScheme: ColorScheme { storage.colorScheme }
    public var themePack: PurahThemePack { storage.themePack }
    public var variant: PurahThemeVariant { storage.variant }
    public var themeId: String { storage.themeId }
    public var surfaceSpec: PurahThemeSurfaceSpec { storage.surfaceSpec }
    public var surface0: Color { storage.surface0 }
    public var surface1: Color { storage.surface1 }
    public var surface2: Color { storage.surface2 }
    public var surface3: Color { storage.surface3 }
    public var surface4: Color { storage.surface4 }
    public var drawerFill: Color { storage.drawerFill }
    public var cardFill: Color { storage.cardFill }
    public var controlFill: Color { storage.controlFill }
    public var controlElevatedFill: Color { storage.controlElevatedFill }
    public var hairlineBorder: Color { storage.hairlineBorder }
    public var innerSpecularBorder: Color { storage.innerSpecularBorder }
    public var cardBorder: Color { storage.cardBorder }
    public var primaryAccent: Color { storage.primaryAccent }
    public var warningAccent: Color { storage.warningAccent }
    public var dangerAccent: Color { storage.dangerAccent }
    public var successAccent: Color { storage.successAccent }
    public var hudFill: Color { storage.hudFill }
    public var hudStrongFill: Color { storage.hudStrongFill }
    public var hudPrimaryInk: Color { storage.hudPrimaryInk }
    public var hudSecondaryInk: Color { storage.hudSecondaryInk }
    public var ambientShadow: Color { storage.ambientShadow }
    public var contactShadow: Color { storage.contactShadow }
    public var destructiveInk: Color { storage.destructiveInk }
    public var elevatedTopCatchlight: Color { storage.elevatedTopCatchlight }
    public var elevatedBottomContactShadow: Color { storage.elevatedBottomContactShadow }
    public var recessedWellFill: Color { storage.recessedWellFill }
    public var recessedTopShadowColor: Color { storage.recessedTopShadowColor }
    public var recessedBottomLipColor: Color { storage.recessedBottomLipColor }

    public var isDark: Bool { colorScheme == .dark }

    /// Tint strength applied over the blurred backdrop for a HUD-glass drawer.
    /// Shared by the real drawer and the theme editor preview so the miniature
    /// stage does not drift from what the user will actually see.
    public var drawerHudTintOpacity: Double {
        let base = isDark ? 0.08 : 0.18
        let scale = isDark ? 0.85 : 0.95
        let lowerBound = isDark ? 0.06 : 0.12
        let upperBound = isDark ? 0.62 : 0.78
        return min(max(base + (variant.drawerFillOpacity - 0.40) * scale, lowerBound), upperBound)
    }

    @MainActor
    public init(colorScheme: ColorScheme) {
        self = ThemeManager.shared.surfaceTokens(for: colorScheme)
    }

    public init(themePack: PurahThemePack, colorScheme: ColorScheme) {
        self.storage = Storage(themePack: themePack, colorScheme: colorScheme)
    }
    public var geometry: PurahThemeGeometry { themePack.geometry }
    public var fontDesign: Font.Design { themePack.typographyStyle.fontDesign }
    public var materialPreset: PurahThemeMaterialPreset { themePack.materialPreset }
    public var borderStyle: PurahThemeBorderStyle { themePack.borderStyle }
    public var auroraEnabled: Bool { variant.auroraEnabled }
    public var auroraStrength: Double { variant.auroraStrength }
    public var glowEnabled: Bool { variant.glowEnabled }
    public var glowStrength: Double { variant.glowStrength }

    // MARK: - Surface Physics Tokens (Legacy & Spec Bridge)
    public var physics: PurahThemeSurfacePhysics { themePack.physics }
    public var backdropMode: PurahThemeBackdropMode { surfaceSpec.backdropMode }
    public var topLightSheenStrength: Double { surfaceSpec.topLightSheenStrength }
    public var grainKind: PurahThemeGrainKind { physics.grainKind }
    public var grainIntensity: Double { surfaceSpec.texture.intensity }
    public var grainScale: Double { surfaceSpec.texture.scale }
    public var elevatedSpecularStrength: Double { physics.elevatedSpecularStrength }
    public var elevatedBottomShadowStrength: Double { physics.elevatedBottomShadowStrength }
    public var recessedInnerShadowStrength: Double { physics.recessedInnerShadowStrength }
    public var railFinish: PurahThemeRailFinish { physics.railFinish }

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
