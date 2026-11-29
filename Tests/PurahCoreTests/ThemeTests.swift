// Tests/PurahCoreTests/ThemeTests.swift
import Testing
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Theme System Tests")
@MainActor
struct ThemeTests {
    private func makeTempDirectory(named name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeUITests", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    private func makePackStore(defaults: UserDefaults, name: String) -> ThemePackStore {
        let directory = makeTempDirectory(named: name)
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ThemePackStore(themesDirectory: directory, defaults: defaults)
    }

    @Test("Defaults to macOS Liquid Native theme with continuous curvature")
    @MainActor
    func testLiquidNativeTheme() {
        let suite = TestDefaults.make(TestDefaults.uniqueName("theme_manager_native"))
        let theme = ThemeManager(defaults: suite)
        #expect(theme.currentStyle == .native)
        #expect(!theme.palette.useGlow)
        #expect(!theme.palette.useRuneCorners)
        #expect(theme.palette.cornerRadius == CGFloat(BuiltInThemePacks.liquidNative.geometry.drawerOuterRadius))
    }

    @Test("AppThemeStyle has single unified Liquid Native style")
    func testSingleUnifiedStyle() {
        #expect(AppThemeStyle.allCases.count == 1)
        #expect(AppThemeStyle.native.displayName.contains("Liquid"))
    }

    @Test("adaptiveInk preserves neon accents in Dark mode and guarantees >=4.5 contrast in Light mode")
    func testAdaptiveInkLightModeContrast() throws {
        let neonHexes = ["#00F5D4", "#FFD60A", "#00E5A3", "#2ED573", "#A78BFA", "#FF9F0A"]
        for hex in neonHexes {
            let base = Color(hex: hex)
            let darkAdapted = base.adaptiveInk(for: .dark)
            #expect(darkAdapted.toHex() == base.toHex(), "Dark mode must keep \(hex) verbatim")

            let lightAdapted = base.adaptiveInk(for: .light)
            let adaptedHex = try #require(lightAdapted.toHex())
            let fg = try #require(HexColor.parse(adaptedHex))
            let ratio = TagTintContrast.contrastRatio(foreground: fg, background: TagTintContrast.lightGlassReference)
            #expect(ratio >= 4.5, "\(hex) adapted to \(adaptedHex) must reach >= 4.5 contrast on light glass, got \(ratio)")
        }
    }

    @Test("PurahSurfaceTokens distinguishes Dark and Light polarity")
    func testSurfaceTokensPolarity() {
        let dark = ThemePalette.surfaceTokens(for: .dark)
        let light = ThemePalette.surfaceTokens(for: .light)
        #expect(dark.isDark == true)
        #expect(light.isDark == false)
    }

    @Test("Theme pack switching updates active pack, tokens, monochrome state, and terminal palette")
    func testBuiltInThemePackSwitching() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_switch"))
        let packStore = makePackStore(defaults: defaults, name: "switch")
        let theme = ThemeManager(defaults: defaults, packStore: packStore)

        #expect(theme.activeThemePack.id == "liquid-native")
        #expect(theme.resolvedVariant(for: .light).glowEnabled == false)
        #expect(
            TerminalColorSchemePalette.spec(
                for: BuiltInThemePacks.liquidNative,
                isDark: true
            ).ansi16.count == 16
        )

        for pack in BuiltInThemePacks.all {
            theme.selectThemePack(id: pack.id)
            #expect(theme.activeThemePack.id == pack.id)
            #expect(PurahSurfaceTokens(themePack: pack, colorScheme: .dark).surface0 == Color(hex: pack.resolvedVariant(forDark: true).surface0Hex))

            let darkSpec = TerminalColorSchemePalette.spec(for: pack, isDark: true)
            let lightSpec = TerminalColorSchemePalette.spec(for: pack, isDark: false)
            #expect(darkSpec.ansi16.count == 16)
            #expect(lightSpec.ansi16.count == 16)
            #expect(darkSpec.ansi16 != lightSpec.ansi16)
        }

        theme.forceMonochromePods = true
        #expect(packStore.forceMonochromePods == true)
        #expect(packStore.effectivePodAccentPolicy == PurahPodAccentPolicy.monochrome)
        theme.forceMonochromePods = false
    }

    @Test("ThemeManager.shared cold access uses the stable shared pack store")
    func testSharedThemeManagerColdAccess() {
        let theme = ThemeManager.shared
        #expect(theme.packStore === ThemePackStore.shared)
        #expect(theme.packStore.themesDirectory.path.hasSuffix("Purah/Themes"))
    }

    @Test("A fresh pack store automatically reloads persisted themes on init")
    func testFreshPackStoreAutoReload() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_auto_reload"))
        let firstStore = makePackStore(defaults: defaults, name: "auto-reload")
        let imported = PurahThemePack(
            id: "com.example.auto-reload",
            name: "Auto Reload",
            materialPreset: .frostedTonal,
            borderStyle: .razorHairline,
            typographyStyle: .sans,
            podAccentPolicy: .perPod,
            dark: PurahThemeVariant(
                surface0Hex: "#101010", surface1Hex: "#101010", surface2Hex: "#101010",
                surface3Hex: "#101010", surface4Hex: "#101010",
                drawerFillHex: "#101010", drawerFillOpacity: 0.8,
                cardFillHex: "#101010", cardFillOpacity: 0.9,
                controlFillHex: "#101010", controlFillOpacity: 0.8,
                controlElevatedFillHex: "#101010", controlElevatedFillOpacity: 0.9,
                hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.1,
                specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.2,
                primaryInkHex: "#FFFFFF", secondaryInkHex: "#AAAAAA", primaryAccentHex: "#2F6FED",
                warningAccentHex: "#FF9F0A", dangerAccentHex: "#FF3B30", successAccentHex: "#30D158",
                auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
                shadowOpacity: 0.2, shadowRadius: 20,
                podPalette: [:],
                terminal: BuiltInThemePacks.defaultDarkTerminal
            ),
            light: nil
        )
        _ = try firstStore.importThemePack(from: JSONEncoder().encode(imported))

        let restoredStore = ThemePackStore(themesDirectory: firstStore.themesDirectory, defaults: defaults)
        #expect(restoredStore.importedPacks.map(\.id) == ["com.example.auto-reload"])
    }

    @Test("Obsidian Mono palette resolves distinct Dark and Light background colors")
    func testDynamicPaletteAppearanceResolution() throws {
        let palette = ThemePalette.palette(
            for: .native,
            themePack: BuiltInThemePacks.obsidianMono
        )
        let darkAppearance = try #require(NSAppearance(named: .darkAqua))
        let lightAppearance = try #require(NSAppearance(named: .aqua))

        var rawDarkHex: String?
        darkAppearance.performAsCurrentDrawingAppearance {
            rawDarkHex = palette.background.toHex()
        }
        var rawLightHex: String?
        lightAppearance.performAsCurrentDrawingAppearance {
            rawLightHex = palette.background.toHex()
        }

        let darkHex = try #require(rawDarkHex)
        let lightHex = try #require(rawLightHex)

        #expect(darkHex == BuiltInThemePacks.obsidianMono.dark?.surface0Hex)
        #expect(lightHex == BuiltInThemePacks.obsidianMono.light?.surface0Hex)
        #expect(darkHex != lightHex)
    }

    @Test("Theme pack selection persists across an isolated store reinitialization")
    func testThemePackPersistenceAcrossReinitialization() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_persist"))
        let packStore = makePackStore(defaults: defaults, name: "persist")
        let first = ThemeManager(defaults: defaults, packStore: packStore)
        first.selectThemePack(id: "obsidian-mono")

        let restoredStore = ThemePackStore(themesDirectory: packStore.themesDirectory, defaults: defaults)
        let second = ThemeManager(defaults: defaults, packStore: restoredStore)
        #expect(second.activeThemePack.id == "obsidian-mono")
        #expect(PurahSurfaceTokens(themePack: second.activeThemePack, colorScheme: .light).materialPreset == .frostedTonal)
    }

    @Test("AppAppearanceMode persists across ThemeManager instances and resolves NSAppearance")
    func testAppearanceModePersistenceAndResolution() {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_appearance"))

        let first = ThemeManager(defaults: defaults)
        #expect(first.appearanceMode == .system)
        #expect(first.resolvedNSAppearance == nil)

        first.appearanceMode = .dark
        #expect(first.resolvedNSAppearance?.name == .darkAqua)

        let second = ThemeManager(defaults: defaults)
        #expect(second.appearanceMode == .dark)

        second.appearanceMode = .light
        #expect(second.resolvedNSAppearance?.name == .aqua)

        let third = ThemeManager(defaults: defaults)
        #expect(third.appearanceMode == .light)
    }

    @Test("Batch 1C settings views instantiate across market segments")
    func testBatch1CSettingsViewsInstantiate() {
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make(TestDefaults.uniqueName("batch_1c_views")))

        _ = PluginMarketplaceView(store: store)
        _ = PluginMarketplaceView(store: store, segment: .constant(.themes))
        _ = GeneralSettingsView(store: store)
        _ = GeneralSettingsView(store: store) {
            ThemeManager.shared.selectThemePack(id: BuiltInThemePacks.obsidianMono.id)
        }
    }

    @Test("reloadFromDefaults restores preferences and imported packs from disk")
    func testReloadFromDefaultsRestoresThemeState() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_reload_defaults"))
        let packStore = makePackStore(defaults: defaults, name: "reload")
        let manager = ThemeManager(defaults: defaults, packStore: packStore)

        let imported = PurahThemePack(
            id: "com.example.reload",
            name: "Reload Theme",
            summary: "Reloaded from defaults",
            materialPreset: .frostedTonal,
            borderStyle: .razorHairline,
            typographyStyle: .sans,
            podAccentPolicy: .monochrome,
            dark: PurahThemeVariant(
                surface0Hex: "#101010", surface1Hex: "#101010", surface2Hex: "#101010", surface3Hex: "#101010", surface4Hex: "#101010",
                drawerFillHex: "#101010", drawerFillOpacity: 0.8, cardFillHex: "#101010", cardFillOpacity: 0.9,
                controlFillHex: "#101010", controlFillOpacity: 0.8, controlElevatedFillHex: "#101010", controlElevatedFillOpacity: 0.9,
                hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.1, specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.2,
                primaryInkHex: "#FFFFFF", secondaryInkHex: "#AAAAAA", primaryAccentHex: "#2F6FED",
                warningAccentHex: "#FF9F0A", dangerAccentHex: "#FF3B30", successAccentHex: "#30D158",
                auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
                shadowOpacity: 0.2, shadowRadius: 20,
                podPalette: [:],
                terminal: BuiltInThemePacks.defaultDarkTerminal
            ),
            light: nil
        )
        _ = try packStore.importThemePack(from: JSONEncoder().encode(imported))

        defaults.set(imported.id, forKey: ThemePackStore.activeThemePackIdKey)
        defaults.set(true, forKey: ThemePackStore.forceMonochromePodsKey)

        manager.reloadFromDefaults()

        #expect(manager.activeThemePackId == imported.id)
        #expect(manager.activeThemePack.id == imported.id)
        #expect(manager.forceMonochromePods)
        #expect(manager.availableThemePacks.contains { $0.id == imported.id })
        #expect(packStore.effectivePodAccentPolicy == .monochrome)
    }

    @Test("Font resolver honors installed fonts, system aliases, and safe fallbacks")
    func testPurahFontResolverFallbacks() {
        #expect(PurahFontResolver.isFontInstalled("Menlo"))
        #expect(PurahFontResolver.isFontInstalled("New York"))
        #expect(PurahFontResolver.isFontInstalled("SF Mono"))
        #expect(PurahFontResolver.isFontInstalled("Helvetica Neue"))
        #expect(PurahFontResolver.isFontInstalled("Songti SC"))
        #expect(!PurahFontResolver.isFontInstalled("NonExistentPurahFontXYZ"))

        #expect(PurahFontResolver.systemDesignAlias(for: "New York") == .serif)
        #expect(PurahFontResolver.systemDesignAlias(for: "SF Mono") == .monospaced)
        #expect(PurahFontResolver.systemDesignAlias(for: "SF Pro") == .default)
        #expect(PurahFontResolver.systemDesignAlias(for: "Menlo") == nil)

        #expect(
            PurahFontResolver.resolvedFontFamilyName(
                preferredFamily: "New York",
                cjkFamily: "Songti SC",
                isCJKLocale: false
            ) == "New York"
        )
        #expect(
            PurahFontResolver.resolvedFontFamilyName(
                preferredFamily: "New York",
                cjkFamily: "Songti SC",
                isCJKLocale: true
            ) == "Songti SC"
        )
        #expect(
            PurahFontResolver.resolvedFontFamilyName(
                preferredFamily: "NonExistentPurahFontXYZ",
                cjkFamily: "NonExistentPurahFontCJK",
                isCJKLocale: true
            ) == nil
        )
    }

    @Test("Surface typography helpers route through theme packs")
    func testSurfaceTypographyHelpers() {
        let tokens = PurahSurfaceTokens(themePack: BuiltInThemePacks.daylightPaper, colorScheme: .light)
        #expect(tokens.titleTracking == 0.15)
        #expect(tokens.labelTracking == 0.5)
        #expect(!tokens.uppercaseSectionLabels)

        let fallbackFont = PurahFontResolver.resolvedFont(
            preferredFamily: "NonExistentPurahFontXYZ",
            cjkFamily: nil,
            fallbackDesign: .serif,
            size: 12,
            weight: .regular,
            isCJKLocale: false
        )
        _ = fallbackFont
        _ = tokens.displayFont(size: 13)
        _ = tokens.bodyFont(size: 11)
        _ = tokens.monoFont(size: 10)
    }

    @Test("All built-in theme semantic and ink colors meet WCAG AA (>= 4.5:1) against their drawer background")
    func testBuiltInThemeSemanticContrastAA() throws {
        func composite(fg: HexColor.Components, alpha: Double, over bg: HexColor.Components) -> HexColor.Components {
            let clamped = min(max(alpha, 0), 1)
            return HexColor.Components(
                red: fg.red * clamped + bg.red * (1 - clamped),
                green: fg.green * clamped + bg.green * (1 - clamped),
                blue: fg.blue * clamped + bg.blue * (1 - clamped),
                alpha: 1.0
            )
        }

        for pack in BuiltInThemePacks.all {
            for isDark in [true, false] {
                let variant = pack.resolvedVariant(forDark: isDark)
                let surface0 = try #require(HexColor.parse(variant.surface0Hex))
                let drawerFill = try #require(HexColor.parse(variant.drawerFillHex))
                let bg = composite(fg: drawerFill, alpha: variant.drawerFillOpacity, over: surface0)

                let pairs: [(String, String)] = [
                    ("primaryInk", variant.primaryInkHex),
                    ("secondaryInk", variant.secondaryInkHex),
                    ("primaryAccent", variant.primaryAccentHex),
                    ("warningAccent", variant.warningAccentHex),
                    ("dangerAccent", variant.dangerAccentHex),
                    ("successAccent", variant.successAccentHex)
                ]
                for (name, hex) in pairs {
                    let fg = try #require(HexColor.parse(hex))
                    let ratio = TagTintContrast.contrastRatio(foreground: fg, background: bg)
                    #expect(
                        ratio >= 4.5,
                        "\(pack.id) (\(isDark ? "dark" : "light")) \(name) \(hex) contrast \(ratio) must be >= 4.5"
                    )
                }
            }
        }
    }
}
