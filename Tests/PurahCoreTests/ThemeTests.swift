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

    @Test("Default themes directory targets Purah/Themes and isolated ThemeManager cold-boots cleanly")
    func testSharedThemeManagerColdAccess() {
        #expect(ThemePackStore.defaultThemesDirectory.path.hasSuffix("Purah/Themes"))
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_cold_boot"))
        let theme = ThemeManager(defaults: defaults)
        #expect(theme.activeThemePack.id == ThemePackStore.liquidNativeId)
        #expect(!theme.packStore.themesDirectory.path.contains("Application Support"))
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

    @Test("A system-semantic pack still takes surfaces, borders, and ink from its own tokens")
    func testSystemSemanticPaletteFollowsThemeTokens() throws {
        let pack = BuiltInThemePacks.liquidNative
        #expect(pack.usesSystemSemanticPalette)
        let palette = ThemePalette.palette(for: .native, themePack: pack)
        let darkAppearance = try #require(NSAppearance(named: .darkAqua))
        let lightAppearance = try #require(NSAppearance(named: .aqua))

        var darkSurface: String?
        darkAppearance.performAsCurrentDrawingAppearance {
            darkSurface = palette.surfaceBackground.toHex()
        }
        var lightSurface: String?
        lightAppearance.performAsCurrentDrawingAppearance {
            lightSurface = palette.surfaceBackground.toHex()
        }

        #expect(darkSurface == pack.dark?.surface1Hex)
        #expect(lightSurface == pack.light?.surface1Hex)
        #expect(darkSurface != lightSurface)
    }

    @Test("Theme pack selection persists across an isolated store reinitialization")
    func testThemePackPersistenceAcrossReinitialization() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_manager_persist"))
        let packStore = makePackStore(defaults: defaults, name: "persist")
        let first = ThemeManager(defaults: defaults, packStore: packStore)
        first.selectThemePack(id: "sheikah-slate")

        let restoredStore = ThemePackStore(themesDirectory: packStore.themesDirectory, defaults: defaults)
        let second = ThemeManager(defaults: defaults, packStore: restoredStore)
        #expect(second.activeThemePack.id == "sheikah-slate")
        #expect(PurahSurfaceTokens(themePack: second.activeThemePack, colorScheme: .light).materialPreset == .slateNeon)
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
        _ = PluginMarketplaceView(store: store, segment: .constant(.themes), onOpenGeneralThemes: {})
        _ = GeneralSettingsView(store: store)
        _ = GeneralSettingsView(store: store) {
            ThemeManager.shared.selectThemePack(id: BuiltInThemePacks.obsidianMono.id)
        }
    }

    @Test("Phase 2 live mini-stage, aperture preview, and sculptor dock instantiate cleanly across built-in themes")
    func testPhase2MiniStageAndTactileSurfacesInstantiate() {
        let store = PurahWorkspaceStore(userDefaults: TestDefaults.make(TestDefaults.uniqueName("phase2_surfaces")))
        let palette = ThemeManager.shared.palette

        for pack in BuiltInThemePacks.all {
            let miniStage = PurahThemeMiniStageView(pack: pack)
            let hosting = NSHostingView(rootView: miniStage.frame(width: 240, height: 58))
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.height >= 58)
        }

        let item = ClipboardItem(type: .text("Phase 2 tactile preview"))
        _ = ClipboardHoverApertureView(item: item, palette: palette)
        _ = LiveRailSculptorDockView(store: store)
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

    @Test("NSFont resolver honors system aliases, traits, and fallbacks")
    func testResolvedNSFont() {
        let newYork = PurahFontResolver.resolvedNSFont(
            preferredFamily: "New York",
            cjkFamily: nil,
            fallbackDesign: .default,
            size: 12
        )
        #expect(newYork.fontName.lowercased().contains("new"))

        let sfMono = PurahFontResolver.resolvedNSFont(
            preferredFamily: "SF Mono",
            cjkFamily: nil,
            fallbackDesign: .default,
            size: 12
        )
        #expect(sfMono.fontDescriptor.symbolicTraits.contains(.monoSpace))

        let menlo = PurahFontResolver.resolvedNSFont(
            preferredFamily: "Menlo",
            cjkFamily: nil,
            fallbackDesign: .default,
            size: 12
        )
        #expect(menlo.familyName == "Menlo")

        let boldMenlo = PurahFontResolver.resolvedNSFont(
            preferredFamily: "Menlo",
            cjkFamily: nil,
            fallbackDesign: .default,
            size: 12,
            weight: .bold
        )
        #expect(boldMenlo.fontDescriptor.symbolicTraits.contains(.bold))

        let italicMenlo = PurahFontResolver.resolvedNSFont(
            preferredFamily: "Menlo",
            cjkFamily: nil,
            fallbackDesign: .default,
            size: 12,
            italic: true
        )
        #expect(italicMenlo.fontDescriptor.symbolicTraits.contains(.italic))

        let fallback = PurahFontResolver.resolvedNSFont(
            preferredFamily: "NonExistentPurahFontXYZ",
            cjkFamily: nil,
            fallbackDesign: .serif,
            size: 12
        )
        #expect(fallback.familyName != "NonExistentPurahFontXYZ")
    }

    @Test("Notes editor typography persists lightweight per-plugin settings")
    func testNotesEditorTypographyPersistence() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("notes_editor_typography"))
        let storage = ScopedPluginStorage(pluginId: "notes_editor_typography", defaults: defaults)
        let state = NotesPluginState(storage: storage)

        #expect(state.editorFontFamily == NotesPluginState.followThemeFontSentinel)
        #expect(state.editorFontSize == NotesPluginState.defaultEditorFontSize)

        state.setEditorFontSize(24)
        #expect(state.editorFontSize == NotesPluginState.maxEditorFontSize)
        state.setEditorFontSize(4)
        #expect(state.editorFontSize == NotesPluginState.minEditorFontSize)
        state.setEditorFontFamily("Menlo")
        state.setEditorFontSize(15)

        let reloaded = NotesPluginState(storage: storage)
        #expect(reloaded.editorFontFamily == "Menlo")
        #expect(reloaded.editorFontSize == 15)
    }

    @Test("Quick Notes Markdown engine scales and overrides editor typography")
    func testQuickNotesMarkdownTypography() {
        let textStorage = NSTextStorage(string: "# Heading\nBody\n```swift\nlet x = 1\n```")
        let typography = NotesEditorTypography(
            preferredFamily: "Menlo",
            cjkFamily: nil,
            fallbackDesign: .default,
            bodySize: 15
        )

        QuickNotesMarkdownHelper.styleAttributedString(
            textStorage,
            accentColor: .controlAccentColor,
            selectedRange: NSRange(location: 0, length: textStorage.length),
            typography: typography
        )

        let attributed = textStorage.attributedSubstring(from: NSRange(location: 0, length: textStorage.length))
        let headingFont = attributed.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let codeFont = attributed.attribute(.font, at: 28, effectiveRange: nil) as? NSFont
        #expect(headingFont?.pointSize == 18)
        #expect(codeFont?.pointSize == 14.5)
        #expect((attributed.attribute(.font, at: 10, effectiveRange: nil) as? NSFont)?.familyName == "Menlo")

        // CJK Follow Theme honors cjkFamily (Songti SC) and theme monoFamily (Menlo)
        let cjkTypography = NotesEditorTypography(
            preferredFamily: "New York",
            displayFamily: "New York",
            monoFamily: "Menlo",
            cjkFamily: "Songti SC",
            fallbackDesign: .serif,
            bodySize: 13,
            isCJKLocale: true
        )
        #expect(cjkTypography.bodyFont().familyName == "Songti SC")
        #expect(cjkTypography.headingFont(level: 1).familyName == "Songti SC")
        #expect(cjkTypography.monoFont().familyName == "Menlo")

        // Strict 3-tier priority: Custom Font > Theme Font > System Font
        let paperTokens = PurahSurfaceTokens(themePack: BuiltInThemePacks.daylightPaper, colorScheme: .light)
        let customOverridesTheme = NotesEditorTypography.resolve(
            tokens: paperTokens,
            overrideFontFamily: "Menlo",
            bodySize: 13
        )
        #expect(customOverridesTheme.bodyFont().familyName == "Menlo")
        #expect(customOverridesTheme.headingFont(level: 1).familyName == "Menlo")

        // Missing custom font degrades to Theme Pack font (Tier 2), not skipping it
        let missingCustomFallsBackToTheme = NotesEditorTypography.resolve(
            tokens: paperTokens,
            overrideFontFamily: "NonExistentCustomFontXYZ",
            bodySize: 13
        )
        #expect(missingCustomFallsBackToTheme.preferredFamily == BuiltInThemePacks.daylightPaper.typography.displayFontFamily)
        #expect(missingCustomFallsBackToTheme.cjkFamily == BuiltInThemePacks.daylightPaper.typography.cjkFontFamily)

        // Theme without custom families degrades to macOS System Font (Tier 3)
        let liquidTokens = PurahSurfaceTokens(themePack: BuiltInThemePacks.liquidNative, colorScheme: .light)
        let systemFallback = NotesEditorTypography.resolve(
            tokens: liquidTokens,
            overrideFontFamily: "",
            bodySize: 13
        )
        #expect(systemFallback.preferredFamily == nil)
        #expect(systemFallback.bodyFont().pointSize == 13)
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

    @Test("contrastingSolidInk achieves >= 4.5:1 WCAG contrast across solid button fills and all 5 built-in themes")
    func testContrastingSolidInkWCAGContrast() throws {
        let benchmarkHexes: [(label: String, hex: String)] = [
            ("macOS Blue", "#007AFF"),
            ("Translate Role Blue", "#5BA8FF"),
            ("Sheikah Cyan", "#00F5D4"),
            ("Braun Orange Bright", "#FF581A"),
            ("Braun Orange Deep", "#B83500"),
            ("Forest Green", "#15803D"),
            ("Obsidian Silver", "#D6D8DB")
        ]

        for entry in benchmarkHexes {
            let bgColor = Color(hex: entry.hex)
            let inkColor = bgColor.contrastingSolidInk
            let bgHex = try #require(bgColor.toHex())
            let inkHex = try #require(inkColor.toHex())
            let bgComp = try #require(HexColor.parse(bgHex))
            let inkComp = try #require(HexColor.parse(inkHex))
            let ratio = TagTintContrast.contrastRatio(foreground: inkComp, background: bgComp)
            #expect(
                ratio >= 4.5,
                "\(entry.label) (\(entry.hex)) with ink \(inkHex) contrast \(ratio) must be >= 4.5"
            )
        }

        // Bright fills must pick dark ink #0D1117; deep fills must pick white #FFFFFF
        #expect(Color(hex: "#00F5D4").contrastingSolidInk.toHex() == "#0D1117")
        #expect(Color(hex: "#D6D8DB").contrastingSolidInk.toHex() == "#0D1117")
        #expect(Color(hex: "#B83500").contrastingSolidInk.toHex() == "#FFFFFF")
        #expect(Color(hex: "#15803D").contrastingSolidInk.toHex() == "#FFFFFF")

        // All 5 built-in themes' primaryAccent & successAccent (Dark & Light)
        for pack in BuiltInThemePacks.all {
            for isDark in [true, false] {
                let variant = pack.resolvedVariant(forDark: isDark)
                for (name, hex) in [
                    ("primaryAccent", variant.primaryAccentHex),
                    ("successAccent", variant.successAccentHex)
                ] {
                    let bgColor = Color(hex: hex)
                    let inkColor = bgColor.contrastingSolidInk
                    let bgComp = try #require(HexColor.parse(hex))
                    let inkHex = try #require(inkColor.toHex())
                    let inkComp = try #require(HexColor.parse(inkHex))
                    let ratio = TagTintContrast.contrastRatio(foreground: inkComp, background: bgComp)
                    #expect(
                        ratio >= 4.5,
                        "\(pack.id) (\(isDark ? "dark" : "light")) \(name) \(hex) with ink \(inkHex) contrast \(ratio) must be >= 4.5"
                    )
                }
            }
        }
    }

    @Test("Single-mode theme packs lock PurahSurfaceTokens, ThemeManager.resolvedNSAppearance, and effectiveColorScheme")
    func testSingleModeThemeAppearanceLock() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_single_mode_lock"))
        let packStore = makePackStore(defaults: defaults, name: "single-mode-lock")

        let darkVariant = PurahThemeVariant(
            surface0Hex: "#121318", surface1Hex: "#171920", surface2Hex: "#1E212B",
            surface3Hex: "#242834", surface4Hex: "#2B303E",
            drawerFillHex: "#14161D", drawerFillOpacity: 0.96,
            cardFillHex: "#1D202A", cardFillOpacity: 0.96,
            controlFillHex: "#242834", controlFillOpacity: 0.94,
            controlElevatedFillHex: "#2D3240", controlElevatedFillOpacity: 0.98,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.14,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.24,
            primaryInkHex: "#F4F6FA", secondaryInkHex: "#9DA5B4",
            primaryAccentHex: "#38BDF8", warningAccentHex: "#FBBF24",
            dangerAccentHex: "#F87171", successAccentHex: "#34D399",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.4, shadowRadius: 20,
            podPalette: [:], terminal: BuiltInThemePacks.defaultDarkTerminal
        )
        let lightVariant = PurahThemeVariant(
            surface0Hex: "#FAF7F0", surface1Hex: "#F3EEE3", surface2Hex: "#EAE3D5",
            surface3Hex: "#DFD7C5", surface4Hex: "#D3C9B5",
            drawerFillHex: "#FAF7F0", drawerFillOpacity: 0.98,
            cardFillHex: "#F1ECE0", cardFillOpacity: 0.98,
            controlFillHex: "#EAE3D5", controlFillOpacity: 0.96,
            controlElevatedFillHex: "#FFFDF8", controlElevatedFillOpacity: 0.99,
            hairlineBorderHex: "#3D3226", hairlineBorderOpacity: 0.20,
            specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.80,
            primaryInkHex: "#231E18", secondaryInkHex: "#655C50",
            primaryAccentHex: "#A23B14", warningAccentHex: "#8A5B0A",
            dangerAccentHex: "#8C261C", successAccentHex: "#1F6B4E",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.14, shadowRadius: 14,
            podPalette: [:], terminal: BuiltInThemePacks.defaultLightTerminal
        )

        let darkOnlyPack = PurahThemePack(
            id: "com.example.dark-only",
            name: "Dark Only",
            materialPreset: .frostedTonal,
            borderStyle: .razorHairline,
            typographyStyle: .sans,
            podAccentPolicy: .perPod,
            dark: darkVariant,
            light: nil
        )
        let lightOnlyPack = PurahThemePack(
            id: "com.example.light-only",
            name: "Light Only",
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            typographyStyle: .serif,
            podAccentPolicy: .perPod,
            dark: nil,
            light: lightVariant
        )

        _ = try packStore.importThemePack(from: JSONEncoder().encode(darkOnlyPack))
        _ = try packStore.importThemePack(from: JSONEncoder().encode(lightOnlyPack))

        let theme = ThemeManager(defaults: defaults, packStore: packStore)

        // PurahSurfaceTokens forces polarity even when queried with opposite ColorScheme
        let darkTokensInLightEnv = PurahSurfaceTokens(themePack: darkOnlyPack, colorScheme: .light)
        #expect(darkTokensInLightEnv.isDark == true)
        #expect(darkTokensInLightEnv.colorScheme == .dark)
        #expect(darkTokensInLightEnv.variant.surface0Hex == "#121318")

        let lightTokensInDarkEnv = PurahSurfaceTokens(themePack: lightOnlyPack, colorScheme: .dark)
        #expect(lightTokensInDarkEnv.isDark == false)
        #expect(lightTokensInDarkEnv.colorScheme == .light)
        #expect(lightTokensInDarkEnv.variant.surface0Hex == "#FAF7F0")

        // ThemeManager locks resolvedNSAppearance and effectiveColorScheme regardless of appearanceMode
        theme.appearanceMode = .light
        theme.selectThemePack(id: darkOnlyPack.id)
        #expect(theme.resolvedNSAppearance?.name == .darkAqua)
        #expect(theme.effectiveColorScheme(fallback: .light) == .dark)

        theme.appearanceMode = .dark
        theme.selectThemePack(id: lightOnlyPack.id)
        #expect(theme.resolvedNSAppearance?.name == .aqua)
        #expect(theme.effectiveColorScheme(fallback: .dark) == .light)

        // Switching back to a dual-mode pack restores user appearanceMode
        theme.selectThemePack(id: BuiltInThemePacks.liquidNative.id)
        #expect(theme.resolvedNSAppearance?.name == .darkAqua)
        theme.appearanceMode = .system
        #expect(theme.resolvedNSAppearance == nil)
        #expect(theme.effectiveColorScheme(fallback: .light) == .light)
    }

    @Test("Sheikah Slate Menlo long event title never compresses nextUpRow Join pill")
    func testSheikahSlateCalendarNextUpJoinButtonNotCompressed() throws {
        let theme = ThemeManager.shared
        let originalPackId = theme.activeThemePackId
        let originalMono = theme.forceMonochromePods
        defer {
            theme.forceMonochromePods = originalMono
            theme.selectThemePack(id: originalPackId)
        }
        theme.forceMonochromePods = false
        theme.selectThemePack(id: BuiltInThemePacks.sheikahSlate.id)

        let suiteName = TestDefaults.uniqueName("sheikah_calendar_join_pill")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "calendar_join_test", defaults: defaults)
        let state = CalendarPluginState(
            storage: storage,
            permissionStatus: { .authorized },
            eventFetcher: { _ in [] }
        )
        state.scope = .next7Days
        state.isDecomposed = false
        state.isUsingRealCalendar = true

        let now = Date()
        let longTitle = "K12p EVT Seasalt POR Reading Review Sync"
        let meetURL = try #require(URL(string: "https://meet.example.com"))
        let upcoming = CalendarEventItem(
            id: "evt-long-next-up",
            title: longTitle,
            location: "Studio",
            calendarTitle: "Work",
            colorHex: "#5EB0F2",
            url: meetURL,
            startTime: now.addingTimeInterval(600),
            endTime: now.addingTimeInterval(2400)
        )
        let later = CalendarEventItem(
            id: "evt-later",
            title: "Follow-up Sync",
            location: "",
            calendarTitle: "Work",
            colorHex: "#5EB0F2",
            startTime: now.addingTimeInterval(5400),
            endTime: now.addingTimeInterval(7200)
        )
        state.events = [upcoming, later]

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = state.events

        let size = CGSize(width: 340, height: 320)
        let appearance = try #require(NSAppearance(named: .darkAqua))
        let view = CalendarDrawerView(state: state, store: store)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background(Color(hex: "#0E1219"))
            .environment(\.colorScheme, .dark)
            .fontDesign(PurahSurfaceTokens(themePack: BuiltInThemePacks.sheikahSlate, colorScheme: .dark).fontDesign)

        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        hosting.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }

        #expect(hosting.fittingSize.width <= size.width + 0.5)

        let pixelW = Int(size.width)
        let pixelH = Int(size.height)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = size
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }

        // Measure the horizontal span of the solid `#5EB0F2` Join capsule inside the top nextUpRow band (y: 0..<95).
        // When crushed to `[📹 :]` the capsule was ~24pt wide; uncompressed `[📹 Join]` is >= 44pt wide.
        let targetBlue = try #require(HexColor.parse("#5EB0F2"))
        var maxPillWidth = 0
        for y in 0..<95 {
            var rowMinX: Int?
            var rowMaxX: Int?
            for x in (pixelW / 2)..<pixelW {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                let dr = abs(c.redComponent - targetBlue.red)
                let dg = abs(c.greenComponent - targetBlue.green)
                let db = abs(c.blueComponent - targetBlue.blue)
                if dr < 0.14 && dg < 0.14 && db < 0.14 {
                    rowMinX = min(rowMinX ?? x, x)
                    rowMaxX = max(rowMaxX ?? x, x)
                }
            }
            if let minX = rowMinX, let maxX = rowMaxX {
                maxPillWidth = max(maxPillWidth, maxX - minX + 1)
            }
        }
        #expect(maxPillWidth >= 44, "nextUpRow Join capsule was crushed horizontally (width=\(maxPillWidth)pt)")
    }
}
