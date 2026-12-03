import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@Suite("Theme Pack Engine", .serialized)
@MainActor
struct ThemePackTests {

    private func makeThemeStore(directoryName: String, defaults: UserDefaults) throws -> ThemePackStore {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeTests", isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ThemePackStore(themesDirectory: directory, defaults: defaults)
    }

    private func variant(
        surface: String = "#101010",
        accent: String = "#2F6FED",
        terminal: PurahThemeTerminalPalette = BuiltInThemePacks.defaultDarkTerminal,
        podPalette: [String: String] = [:]
    ) -> PurahThemeVariant {
        PurahThemeVariant(
            surface0Hex: surface, surface1Hex: surface, surface2Hex: surface, surface3Hex: surface, surface4Hex: surface,
            drawerFillHex: surface, drawerFillOpacity: 0.8, cardFillHex: surface, cardFillOpacity: 0.9,
            controlFillHex: surface, controlFillOpacity: 0.8, controlElevatedFillHex: surface, controlElevatedFillOpacity: 0.9,
            hairlineBorderHex: "#FFFFFF", hairlineBorderOpacity: 0.1, specularBorderHex: "#FFFFFF", specularBorderOpacity: 0.2,
            primaryInkHex: "#FFFFFF", secondaryInkHex: "#AAAAAA", primaryAccentHex: accent,
            warningAccentHex: "#FF9F0A", dangerAccentHex: "#FF3B30", successAccentHex: "#30D158",
            auroraEnabled: false, auroraStrength: 0, glowEnabled: false, glowStrength: 0,
            shadowOpacity: 0.2, shadowRadius: 20, podPalette: podPalette, terminal: terminal
        )
    }

    @Test("Typography schema round-trips, clamps tracking, and decodes legacy packs")
    func testThemeTypographySchema() throws {
        let typography = PurahThemeTypography(
            displayFontFamily: "Helvetica Neue",
            bodyFontFamily: nil,
            monoFontFamily: "SF Mono",
            cjkFontFamily: "Songti SC",
            titleTracking: -9,
            labelTracking: 11,
            uppercaseSectionLabels: true
        )
        let data = try JSONEncoder().encode(typography)
        let decoded = try JSONDecoder().decode(PurahThemeTypography.self, from: data)
        #expect(decoded.titleTracking == -1)
        #expect(decoded.labelTracking == 4)
        #expect(decoded.uppercaseSectionLabels)

        let legacyJSON = """
        {"schemaVersion":1,"id":"legacy-pack","name":"Legacy","materialPreset":"liquidGlass","borderStyle":"refractiveDoubleRim","typographyStyle":"rounded","podAccentPolicy":"perPod","dark":{"surface0Hex":"#000000"},"light":null}
        """
        let pack = try JSONDecoder().decode(PurahThemePack.self, from: Data(legacyJSON.utf8))
        #expect(pack.typography == .default)
        #expect(pack.schemaVersion == 1)
    }

    @Test("Built-in packs carry complete 10-pod palettes and benchmark typography")
    func testBuiltInBenchmarkThemes() throws {
        let podIDs = Set([
            "ai", "calendar", "clipboard", "shelf", "vitals",
            "music", "notes", "scripts", "terminal", "todo"
        ])
        #expect(BuiltInThemePacks.obsidianMono.geometry.drawerOuterRadius == 6)
        #expect(BuiltInThemePacks.obsidianMono.typography.uppercaseSectionLabels)

        for pack in BuiltInThemePacks.all {
            #expect(pack.schemaVersion == 2)
            if pack.id == "liquid-native" {
                #expect(pack.typography == .default)
                #expect(pack.dark?.podPalette.isEmpty == true)
                #expect(pack.light?.podPalette.isEmpty == true)
            }
            if pack.id == "sheikah-slate" || pack.id == "daylight-paper" || pack.id == "tactile-studio" {
                for variant in [pack.dark, pack.light].compactMap({ $0 }) {
                    #expect(Set(variant.podPalette.keys) == podIDs)
                    #expect(variant.podPalette.values.allSatisfy { HexColor.parse($0) != nil })
                }
            }
            for variant in [pack.dark, pack.light].compactMap({ $0 }) {
            #expect(variant.terminal.normalizedANSI16(fallback: BuiltInThemePacks.darkTerminalFallback).count == 16)
            }
        }
    }

    private func pack(
        id: String,
        name: String = "Test Theme",
        dark: PurahThemeVariant? = nil,
        light: PurahThemeVariant? = nil,
        accentPolicy: PurahPodAccentPolicy = .perPod
    ) -> PurahThemePack {
        PurahThemePack(
            id: id, name: name, materialPreset: .frostedTonal, borderStyle: .razorHairline,
            typographyStyle: .sans, podAccentPolicy: accentPolicy, dark: dark, light: light
        )
    }

    private func terminal(
        foreground: String = "#FFFFFF",
        ansi16Hex: [String]
    ) -> PurahThemeTerminalPalette {
        PurahThemeTerminalPalette(
            foregroundHex: foreground,
            caretHex: "#FFFFFF",
            selectionHex: "#888888",
            ansi16Hex: ansi16Hex
        )
    }

    @Test("Terminal ANSI normalization never indexes out of bounds")
    func testNormalizedANSI16Safety() {
        let fallback = terminal(ansi16Hex: [])
        let short = terminal(ansi16Hex: ["#FF0000", "zzz", "#00FF00"])
        let full: [String] = (0..<16).map { String(format: "#%06X", $0) }
        let long = full + ["bad", "#FFFFFF"]

        #expect(fallback.normalizedANSI16(fallback: fallback).count == 16)
        #expect(fallback.normalizedANSI16(fallback: fallback).allSatisfy { $0 == "#FFFFFF" })
        #expect(short.normalizedANSI16(fallback: fallback).prefix(3) == ["#FF0000", "#FFFFFF", "#00FF00"])
        #expect(short.normalizedANSI16(fallback: fallback).count == 16)
        #expect(short.normalizedANSI16(fallback: BuiltInThemePacks.defaultDarkTerminal).count == 16)
        #expect(terminal(ansi16Hex: full).normalizedANSI16(fallback: fallback) == full)
        #expect(terminal(ansi16Hex: long).normalizedANSI16(fallback: fallback) == full)
    }

    @Test("Built-in theme packs are distinct and contain valid palettes")
    func testBuiltInPacks() {
        let packs = BuiltInThemePacks.all
        #expect(packs.map(\.id) == ["liquid-native", "sheikah-slate", "daylight-paper", "tactile-studio"])
        #expect(Set(packs.map(\.materialPreset)).count == 4)
        #expect(Set(packs.map(\.borderStyle)).count == 4)
        #expect(Set(packs.map(\.typographyStyle)).count == 3)
        #expect(Set(packs.map(\.podAccentPolicy)).count == 1)
        for pack in packs {
            #expect(pack.isBuiltIn)
            #expect(pack.dark != nil)
            #expect(pack.light != nil)
            #expect(pack.supportedAppearances == [.dark, .light])
            for variant in [pack.dark!, pack.light!] {
                let colors = [
                    variant.surface0Hex, variant.surface1Hex, variant.surface2Hex, variant.surface3Hex, variant.surface4Hex,
                    variant.drawerFillHex, variant.cardFillHex, variant.controlFillHex, variant.controlElevatedFillHex,
                    variant.hairlineBorderHex, variant.specularBorderHex, variant.primaryInkHex, variant.secondaryInkHex,
                    variant.primaryAccentHex, variant.warningAccentHex, variant.dangerAccentHex, variant.successAccentHex,
                    variant.terminal.foregroundHex, variant.terminal.caretHex, variant.terminal.selectionHex
                ] + variant.terminal.ansi16Hex
                #expect(colors.allSatisfy { HexColor.parse($0) != nil })
                #expect(variant.terminal.normalizedANSI16(fallback: BuiltInThemePacks.defaultDarkTerminal).count == 16)
            }
        }
        #expect(BuiltInThemePacks.builtIn(id: "sheikah-slate")?.id == "sheikah-slate")
        #expect(BuiltInThemePacks.builtIn(id: "daylight-paper")?.id == "daylight-paper")
        #expect(BuiltInThemePacks.builtIn(id: "tactile-studio")?.id == "tactile-studio")
        #expect(BuiltInThemePacks.builtIn(id: "obsidian-mono") == nil)
        #expect(BuiltInThemePacks.builtIn(id: "missing") == nil)
    }

    @Test("Tolerant decoding falls back safely and ignores unknown keys")
    func testTolerantDecoding() throws {
        let json = """
        {
          "id": "future-pack",
          "name": "Future Pack",
          "unknownRoot": true,
          "materialPreset": "quantum",
          "borderStyle": "plasma",
          "typographyStyle": "klingon",
          "podAccentPolicy": "chaos",
          "geometry": {"unknown": 1},
          "dark": {"unknown": 1, "podPalette": {"ai": "#123456"}}
        }
        """
        let pack = try JSONDecoder().decode(PurahThemePack.self, from: Data(json.utf8))
        #expect(pack.materialPreset == .liquidGlass)
        #expect(pack.borderStyle == .refractiveDoubleRim)
        #expect(pack.typographyStyle == .rounded)
        #expect(pack.podAccentPolicy == .perPod)
        #expect(pack.geometry == PurahThemeGeometry())
        #expect(pack.dark?.podPalette["ai"] == "#123456")
        #expect(pack.isBuiltIn == false)
        #expect(pack.supportedAppearances == [.dark])
    }

    @Test("Single-variant packs lock to their authored polarity and only fall back when empty")
    func testGracefulDegradation() throws {
        let darkOnly = pack(id: "dark-only", dark: variant(surface: "#101010"), light: nil)
        #expect(darkOnly.fixedAppearanceMode == .dark)
        #expect(darkOnly.resolvedVariant(forDark: true).surface0Hex == "#101010")
        #expect(darkOnly.resolvedVariant(forDark: false).surface0Hex == "#101010")

        let lightOnly = pack(id: "light-only", dark: nil, light: variant(surface: "#F2F0EB"))
        #expect(lightOnly.fixedAppearanceMode == .light)
        #expect(lightOnly.resolvedVariant(forDark: false).surface0Hex == "#F2F0EB")
        #expect(lightOnly.resolvedVariant(forDark: true).surface0Hex == "#F2F0EB")

        let emptyPack = pack(id: "empty-pack", dark: nil, light: nil)
        #expect(emptyPack.fixedAppearanceMode == nil)
        #expect(emptyPack.resolvedVariant(forDark: false).surface0Hex == BuiltInThemePacks.liquidNative.light?.surface0Hex)

        for builtIn in BuiltInThemePacks.all {
            #expect(builtIn.fixedAppearanceMode == nil)
        }

        let json = try JSONEncoder().encode(darkOnly)
        let decoded = try JSONDecoder().decode(PurahThemePack.self, from: json)
        #expect(decoded.fixedAppearanceMode == .dark)
        #expect(decoded.previewSwatches(forDark: true).count == 5)
    }

    @Test("Theme pack store CRUD validates and persists safely")
    func testStoreCRUD() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_store"))
        let store = try makeThemeStore(directoryName: "crud", defaults: defaults)
        let valid = pack(id: "com.example.valid", name: "Valid", dark: variant(), light: variant(surface: "#EEEEEE"))
        let validData = try JSONEncoder().encode(valid)
        #expect(try store.importThemePack(from: validData).id == "com.example.valid")
        #expect(store.importedPacks.count == 1)

        #expect(throws: ThemePackStoreError.emptyIdentifier) { try store.importThemePack(from: JSONEncoder().encode(pack(id: ""))) }
        #expect(throws: ThemePackStoreError.emptyName) { try store.importThemePack(from: JSONEncoder().encode(pack(id: "blank-name", name: ""))) }
        #expect(throws: ThemePackStoreError.missingVariants) { try store.importThemePack(from: JSONEncoder().encode(pack(id: "no-variant"))) }
        #expect(throws: ThemePackStoreError.cannotShadowBuiltIn) {
            try store.importThemePack(from: JSONEncoder().encode(pack(
                id: "liquid-native",
                dark: variant(),
                light: variant()
            )))
        }
        #expect(throws: ThemePackStoreError.invalidJSON) { try store.importThemePack(from: Data("{".utf8)) }
        #expect(throws: ThemePackStoreError.invalidHexColor) {
            try store.importThemePack(from: JSONEncoder().encode(pack(
                id: "bad-palette", dark: variant(surface: "#not-hex"), light: variant()
            )))
        }
        #expect(throws: ThemePackStoreError.invalidHexColor) {
            try store.importThemePack(from: JSONEncoder().encode(pack(
                id: "bad-terminal",
                dark: variant(terminal: terminal(ansi16Hex: ["#FF0000", "zsh"])),
                light: variant()
            )))
        }

        let exported = try store.exportThemePack(id: "com.example.valid")
        let roundTrip = try JSONDecoder().decode(PurahThemePack.self, from: exported)
        #expect(roundTrip == valid)

        store.setActiveThemePack(id: "com.example.valid")
        try store.deleteImportedThemePack(id: "com.example.valid")
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        #expect(store.activeThemePack.id == ThemePackStore.liquidNativeId)
        #expect(throws: ThemePackStoreError.notFound) { try store.deleteImportedThemePack(id: "com.example.valid") }
    }

    @Test("Reloading skips corrupt files and built-in shadows")
    func testReload() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_reload"))
        let store = try makeThemeStore(directoryName: "reload", defaults: defaults)
        let good = pack(id: "com.example.good", dark: variant(), light: variant())
        let goodURL = store.themesDirectory.appendingPathComponent("com.example.good.purahtheme")
        try JSONEncoder().encode(good).write(to: goodURL)
        try Data("{bad".utf8).write(to: store.themesDirectory.appendingPathComponent("bad.purahtheme"))
        let shadow = try JSONEncoder().encode(pack(id: "sheikah-slate", dark: variant(), light: variant()))
        try shadow.write(to: store.themesDirectory.appendingPathComponent("shadow.purahtheme"))
        store.reloadImportedThemes()
        #expect(store.importedPacks.map(\.id) == ["com.example.good"])
    }

    @Test("Import creates its directory and filenames do not collide")
    func testImportFilesystemSafety() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_files"))
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeTests", isDirectory: true)
            .appendingPathComponent(TestDefaults.uniqueName("missing-directory"), isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ThemePackStore(themesDirectory: directory, defaults: defaults)

        _ = try store.importThemePack(from: JSONEncoder().encode(pack(id: "a.b", dark: variant(), light: variant())))
        _ = try store.importThemePack(from: JSONEncoder().encode(pack(id: "a_b", dark: variant(), light: variant())))

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        #expect(files.count == 2)
        store.reloadImportedThemes()
        #expect(Set(store.importedPacks.map(\.id)) == ["a.b", "a_b"])
    }

    @Test("Reloading validates every imported pack")
    func testReloadRejectsInvalidPacks() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_invalid_reload"))
        let store = try makeThemeStore(directoryName: "invalid-reload", defaults: defaults)
        let valid = pack(id: "com.example.valid", dark: variant(), light: variant())
        try JSONEncoder().encode(valid).write(to: store.themesDirectory.appendingPathComponent("valid.purahtheme"))
        try JSONEncoder().encode(pack(id: "  ", dark: variant())).write(to: store.themesDirectory.appendingPathComponent("empty-id.purahtheme"))
        try JSONEncoder().encode(pack(
            id: "bad-hex",
            dark: variant(terminal: terminal(ansi16Hex: Array(repeating: "invalid", count: 3)))
        )).write(to: store.themesDirectory.appendingPathComponent("bad-hex.purahtheme"))

        store.reloadImportedThemes()
        #expect(store.importedPacks.map(\.id) == ["com.example.valid"])
    }

    @Test("Monochrome precedence and active-theme deletion remain stable")
    func testMonochromePrecedenceAndDeletion() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_monochrome"))
        let store = try makeThemeStore(directoryName: "monochrome-delete", defaults: defaults)
        let themed = pack(
            id: "com.example.monochrome",
            dark: variant(accent: "#ABCDEF"),
            light: variant(accent: "#ABCDEF"),
            accentPolicy: .monochrome
        )
        _ = try store.importThemePack(from: JSONEncoder().encode(themed))
        store.setActiveThemePack(id: "com.example.monochrome")

        #expect(store.resolvedPodHex(for: "ai", isDark: true, userCustomHex: "#123456", manifestDefaultHex: "#000000") == "#123456")
        store.setForceMonochromePods(true)
        #expect(store.resolvedPodHex(for: "ai", isDark: true, userCustomHex: "#123456", manifestDefaultHex: "#000000") == "#ABCDEF")

        store.setForceMonochromePods(false)
        try store.deleteImportedThemePack(id: "com.example.monochrome")
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        store.reloadImportedThemes()
        #expect(store.importedPacks.isEmpty)
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        #expect(store.activeThemePack.id == ThemePackStore.liquidNativeId)
    }

    @Test("Pod accent priority follows user, force, theme, then manifest")
    func testPodAccentPriority() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_pod"))
        let store = try makeThemeStore(directoryName: "pods", defaults: defaults)
        let themed = pack(
            id: "com.example.pod", dark: variant(accent: "#ABCDEF", podPalette: ["ai": "#123456"]),
            light: variant(accent: "#ABCDEF", podPalette: ["ai": "#123456"])
        )
        _ = try store.importThemePack(from: JSONEncoder().encode(themed))
        store.setActiveThemePack(id: "com.example.pod")

        #expect(store.effectivePodAccentPolicy == .perPod)
        #expect(store.resolvedPodHex(for: "ai", isDark: true, userCustomHex: "#654321", manifestDefaultHex: "#000000") == "#654321")
        #expect(store.resolvedPodHex(for: "ai", isDark: true, userCustomHex: nil, manifestDefaultHex: "#000000") == "#123456")
        #expect(store.resolvedPodHex(for: "notes", isDark: true, userCustomHex: nil, manifestDefaultHex: "#000000") == "#000000")

        store.setForceMonochromePods(true)
        #expect(store.effectivePodAccentPolicy == .monochrome)
        #expect(store.resolvedPodHex(for: "ai", isDark: true, userCustomHex: "#654321", manifestDefaultHex: "#000000") == "#ABCDEF")
    }

    @Test("Backup round-trip imports themes and legacy backups decode without themes")
    func testBackupThemes() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_backup"))
        let store = try makeThemeStore(directoryName: "backup", defaults: defaults)
        let theme = pack(id: "com.example.backup-theme", dark: variant(), light: variant())
        _ = try store.importThemePack(from: JSONEncoder().encode(theme))
        let workspace = PurahWorkspaceStore(userDefaults: defaults)
        let backupData = try PurahConfigBackupManager.exportBackupData(from: workspace, defaults: defaults, themeStore: store)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(PurahConfigurationBackup.self, from: backupData)
        #expect(decoded.importedThemes?.map(\.id) == ["com.example.backup-theme"])

        let restoreDefaults = TestDefaults.make(TestDefaults.uniqueName("theme_restore"))
        let restoreDirectory = store.themesDirectory.appendingPathComponent("restore", isDirectory: true)
        try FileManager.default.createDirectory(at: restoreDirectory, withIntermediateDirectories: true)
        let restoreStore = ThemePackStore(themesDirectory: restoreDirectory, defaults: restoreDefaults)
        let restoreWorkspace = PurahWorkspaceStore(userDefaults: restoreDefaults)
        try PurahConfigBackupManager.importBackupData(backupData, into: restoreWorkspace, defaults: restoreDefaults, themeStore: restoreStore)
        #expect(restoreStore.importedPacks.map(\.id) == ["com.example.backup-theme"])

        let legacy = """
        {"schemaVersion":2,"appVersion":"0.2.0","exportedAt":"2026-01-01T00:00:00Z","settings":{}}
        """
        let legacyBackup = try decoder.decode(PurahConfigurationBackup.self, from: Data(legacy.utf8))
        #expect(legacyBackup.importedThemes == nil)
    }

    @Test("ThemePackStore persists active pack and force-monochrome preference")
    func testThemePackPersistenceKeys() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_persistence_keys"))
        let store = try makeThemeStore(directoryName: "persistence-keys", defaults: defaults)
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        #expect(defaults.bool(forKey: ThemePackStore.forceMonochromePodsKey) == false)

        store.setActiveThemePack(id: "sheikah-slate")
        store.setForceMonochromePods(true)
        #expect(defaults.string(forKey: ThemePackStore.activeThemePackIdKey) == "sheikah-slate")
        #expect(defaults.bool(forKey: ThemePackStore.forceMonochromePodsKey) == true)

        let restored = ThemePackStore(themesDirectory: store.themesDirectory, defaults: defaults)
        #expect(restored.activeThemePackId == "sheikah-slate")
        #expect(restored.forceMonochromePods == true)
    }

    @Test("Stale activeThemePackId normalizes back to liquid-native on init and reload")
    func testStaleActiveThemePackIdNormalizesToLiquidNative() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_stale_id"))
        defaults.set("com.missing.deleted-theme", forKey: ThemePackStore.activeThemePackIdKey)

        let store = try makeThemeStore(directoryName: "stale-id", defaults: defaults)
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        #expect(defaults.string(forKey: ThemePackStore.activeThemePackIdKey) == ThemePackStore.liquidNativeId)

        defaults.set("com.another.ghost-theme", forKey: ThemePackStore.activeThemePackIdKey)
        store.reloadPreferencesFromDefaults()
        #expect(store.activeThemePackId == ThemePackStore.liquidNativeId)
        #expect(defaults.string(forKey: ThemePackStore.activeThemePackIdKey) == ThemePackStore.liquidNativeId)
    }

    @Test("Reloading skips oversized .purahtheme files above the 2 MB cap")
    func testReloadSkipsOversizedThemeFile() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_oversized_reload"))
        let store = try makeThemeStore(directoryName: "oversized-reload", defaults: defaults)
        let oversizedURL = store.themesDirectory.appendingPathComponent("huge.purahtheme")
        let payload = Data(repeating: 0x20, count: ThemePackStore.maxThemePackBytes + 1024)
        try payload.write(to: oversizedURL, options: .atomic)

        store.reloadImportedThemes()
        #expect(store.importedPacks.isEmpty)
    }

    @Test("Schema v2 surface physics clamp cleanly and decode v1 packs seamlessly")
    func testSurfacePhysicsSchemaV2AndV1Compat() throws {
        let clamped = PurahThemeSurfacePhysics(
            backdropMode: .frostedMaterial,
            topLightSheenStrength: 2.5,
            grainKind: .anodizedMetal,
            grainIntensity: -0.4,
            grainScale: 9.0,
            elevatedSpecularStrength: 0.85,
            elevatedBottomShadowStrength: 1.5,
            recessedInnerShadowStrength: -0.1,
            railFinish: .machinedMetal
        )
        #expect(clamped.topLightSheenStrength == 1.0)
        #expect(clamped.grainIntensity == 0.0)
        #expect(clamped.grainScale == 2.0)
        #expect(clamped.elevatedSpecularStrength == 0.85)
        #expect(clamped.elevatedBottomShadowStrength == 1.0)
        #expect(clamped.recessedInnerShadowStrength == 0.0)

        let roundTrip = try JSONDecoder().decode(
            PurahThemeSurfacePhysics.self,
            from: JSONEncoder().encode(clamped)
        )
        #expect(roundTrip == clamped)

        // Built-in + market reference themes carry distinct rail finishes and surface physics
        let railFinishes = Set(BuiltInThemePacks.allReferencePacksForTests.map(\.physics.railFinish))
        #expect(railFinishes.count == 5)
        #expect(BuiltInThemePacks.liquidNative.physics.backdropMode == .hudGlass)
        #expect(BuiltInThemePacks.obsidianMono.physics.backdropMode == .opaqueMatte)
        #expect(BuiltInThemePacks.obsidianMono.physics.grainKind == .anodizedMetal)
        #expect(BuiltInThemePacks.sheikahSlate.physics.backdropMode == .opaqueMatte)
        #expect(BuiltInThemePacks.sheikahSlate.physics.grainKind == .etchedSlate)
        #expect(BuiltInThemePacks.daylightPaper.physics.backdropMode == .opaqueMatte)
        #expect(BuiltInThemePacks.daylightPaper.physics.grainKind == .cottonPaper)
        #expect(BuiltInThemePacks.tactileStudio.physics == PurahThemeSurfacePhysics.defaultPhysics(for: .neumorphicSoft))
        #expect(BuiltInThemePacks.tactileStudio.physics.backdropMode == .opaqueMatte)
        #expect(BuiltInThemePacks.tactileStudio.physics.grainKind == .ceramicMatte)
        #expect(BuiltInThemePacks.tactileStudio.physics.railFinish == .moldedSilicone)

        // v1 JSON without `physics` decodes cleanly using materialPreset defaults
        let v1JSON = """
        {"schemaVersion":1,"id":"v1-pack","name":"V1 Pack","materialPreset":"mattePaper","borderStyle":"bevelTactile","typographyStyle":"serif","podAccentPolicy":"perPod","dark":null,"light":{"surface0Hex":"#FAF7F0"}}
        """
        let decodedV1 = try JSONDecoder().decode(PurahThemePack.self, from: Data(v1JSON.utf8))
        #expect(decodedV1.schemaVersion == 1)
        #expect(decodedV1.physics == PurahThemeSurfacePhysics.defaultPhysics(for: .mattePaper))
    }

    @Test("Non-destructive ThemePackStore user overrides persist, resolve live, and reset cleanly")
    func testUserTactilityOverrides() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_overrides"))
        let store = try makeThemeStore(directoryName: "overrides", defaults: defaults)
        // Import Obsidian Mono as a Purah-Market theme pack to verify overrides on market themes too
        _ = try store.importThemePack(from: JSONEncoder().encode(BuiltInThemePacks.obsidianMono))
        store.setActiveThemePack(id: "obsidian-mono")

        let baseGrain = BuiltInThemePacks.obsidianMono.physics.grainIntensity
        let baseOpacity = BuiltInThemePacks.obsidianMono.resolvedVariant(forDark: true).drawerFillOpacity

        #expect(!store.hasOverrides(for: "obsidian-mono"))
        #expect(store.resolvedPack(for: "obsidian-mono").physics.grainIntensity == baseGrain)

        store.setOverride(0.92, for: .grainIntensity, themeId: "obsidian-mono")
        store.setOverride(0.75, for: .drawerFillOpacity, themeId: "obsidian-mono")
        store.setOverride(1.4, for: .borderWidth, themeId: "obsidian-mono")

        #expect(store.hasOverrides(for: "obsidian-mono"))
        let resolved = store.resolvedPack(for: "obsidian-mono")
        #expect(resolved.physics.grainIntensity == 0.92)
        // .opaqueMatte enforces a >= 0.82 opacity floor even if a lower value is stored
        #expect(resolved.resolvedVariant(forDark: true).drawerFillOpacity == 0.82)
        #expect(resolved.geometry.borderWidth == 1.4)

        store.setOverride(0.89, for: .drawerFillOpacity, themeId: "obsidian-mono")
        #expect(store.resolvedPack(for: "obsidian-mono").resolvedVariant(forDark: true).drawerFillOpacity == 0.89)
        // Raw pack stays untouched
        #expect(store.rawPack(for: "obsidian-mono")?.physics.grainIntensity == baseGrain)
        #expect(store.rawPack(for: "obsidian-mono")?.resolvedVariant(forDark: true).drawerFillOpacity == baseOpacity)

        // Persists across reload from UserDefaults
        let reloaded = ThemePackStore(themesDirectory: store.themesDirectory, defaults: defaults)
        #expect(reloaded.hasOverrides(for: "obsidian-mono"))
        #expect(reloaded.activeThemePack.physics.grainIntensity == 0.92)

        // Reset restores raw defaults
        reloaded.resetOverrides(for: "obsidian-mono")
        #expect(!reloaded.hasOverrides(for: "obsidian-mono"))
        #expect(reloaded.activeThemePack.physics.grainIntensity == baseGrain)
        #expect(reloaded.activeThemePack.resolvedVariant(forDark: true).drawerFillOpacity == baseOpacity)

        // Default descriptors expose valid localization keys and .opaqueMatte opacity floor >= 0.82
        let obsidianDescriptors = PurahThemeSettingDescriptor.defaultDescriptors(for: BuiltInThemePacks.obsidianMono)
        #expect(obsidianDescriptors.allSatisfy { $0.title.hasPrefix("theme.tactility.") })
        #expect(obsidianDescriptors.first { $0.key == .drawerFillOpacity }?.minValue == 0.82)

        let liquidDescriptors = PurahThemeSettingDescriptor.defaultDescriptors(for: BuiltInThemePacks.liquidNative)
        #expect(liquidDescriptors.first { $0.key == .drawerFillOpacity }?.minValue == 0.40)

        let paperDescriptors = PurahThemeSettingDescriptor.defaultDescriptors(for: BuiltInThemePacks.daylightPaper)
        #expect(paperDescriptors.first { $0.key == .drawerFillOpacity }?.minValue == 0.82)
    }

    @Test("ThemeManager.shared under test is isolated and never mutates UserDefaults.standard")
    func testThemeManagerSharedNeverMutatesUserDefaultsStandard() {
        let standard = UserDefaults.standard
        let preOverridesData = standard.data(forKey: ThemePackStore.themePackOverridesKey)
        let preActiveId = standard.string(forKey: ThemePackStore.activeThemePackIdKey)

        let manager = ThemeManager.shared
        let prevPackId = manager.activeThemePackId
        let prevOverride = manager.overrideValue(for: .grainIntensity, themeId: "obsidian-mono", isDark: true)
        let hadOverridesBefore = manager.hasOverrides(for: "obsidian-mono")
        defer {
            if !hadOverridesBefore {
                manager.resetOverrides(for: "obsidian-mono")
            } else {
                manager.setOverride(prevOverride, for: .grainIntensity, themeId: "obsidian-mono")
            }
            manager.selectThemePack(id: prevPackId)
        }

        manager.selectThemePack(id: "sheikah-slate")
        manager.setOverride(0.91, for: .grainIntensity, themeId: "obsidian-mono")
        #expect(manager.hasOverrides(for: "obsidian-mono"))
        manager.resetOverrides(for: "obsidian-mono")

        #expect(standard.data(forKey: ThemePackStore.themePackOverridesKey) == preOverridesData)
        #expect(standard.string(forKey: ThemePackStore.activeThemePackIdKey) == preActiveId)
    }

    // MARK: - Phase 1 & 2: Orthogonal Surface Spec & Bundle Support

    @Test("All 5 built-in themes explicitly define orthogonal surfaceSpec without style leakage")
    func testBuiltInExplicitSurfaceSpecs() throws {
        for pack in BuiltInThemePacks.all {
            #expect(pack.surfaceSpec != nil, "Built-in theme \(pack.id) must explicitly define surfaceSpec")
            let roundTripped = try JSONDecoder().decode(
                PurahThemeSurfaceSpec.self,
                from: JSONEncoder().encode(pack.resolvedSurfaceSpec())
            )
            #expect(roundTripped == pack.resolvedSurfaceSpec())
        }

        let liquid = BuiltInThemePacks.liquidNative.resolvedSurfaceSpec()
        #expect(liquid.backdropMode == .hudGlass)
        #expect(liquid.hudPillElevated)
        #expect(liquid.recessedFillStyle == .darkenedCutout)
        #expect(liquid.texture.generator == .none)
        #expect(liquid.drawerStrokes.contains { $0.gradientMode == .topDownSpecular && $0.inset > 0 })
        #expect(liquid.renderer == nil)

        let obsidian = BuiltInThemePacks.obsidianMono.resolvedSurfaceSpec()
        #expect(obsidian.backdropMode == .opaqueMatte)
        #expect(!obsidian.hudPillElevated)
        #expect(obsidian.texture.generator == .anisotropicLinear)
        #expect(obsidian.texture.intensity > 0.5)
        #expect(obsidian.renderer == nil)

        let sheikah = BuiltInThemePacks.sheikahSlate.resolvedSurfaceSpec()
        #expect(sheikah.texture.generator == .cellularEtch)
        #expect(sheikah.railBar.tickInterval > 0)
        #expect(sheikah.railBar.centerCreaseOpacity > 0)
        #expect(sheikah.renderer?.rendererId == "purah.sheikah-runes")
        #expect(sheikah.renderer?.chromeMode(for: .drawerContainer) == .augment)
        #expect(sheikah.renderer?.chromeMode(for: .railBar) == .augment)
        #expect(sheikah.wellStrokes.contains { $0.colorRole == .accent })

        let paper = BuiltInThemePacks.daylightPaper.resolvedSurfaceSpec()
        #expect(paper.texture.generator == .organicFiber)
        #expect(paper.texture.blendMode == .multiply)
        #expect(paper.renderer == nil)

        let studio = BuiltInThemePacks.tactileStudio.resolvedSurfaceSpec()
        #expect(studio.recessedFillStyle == .tintedSameSurface)
        #expect(studio.texture.generator == .uniformGaussian)
        #expect(studio.cardOuterShadows.count == 2)
        #expect(studio.cardOuterShadows.contains { $0.colorRole == .specularLight && $0.x < 0 && $0.y < 0 })
        #expect(studio.cardOuterShadows.contains { $0.colorRole == .ambientDark && $0.x > 0 && $0.y > 0 })
        #expect(studio.wellInnerShadows.count == 2)
        #expect(studio.cardStrokes.contains { $0.gradientMode == .diagonalPillow })
        #expect(studio.drawerStrokes.contains { $0.gradientMode == .diagonalPillow })
        #expect(studio.railBar.innerPillowHighlightOpacity > 0.3)
    }

    @Test("Legacy v1/v2 packs without surfaceSpec deterministically synthesize PurahThemeSurfaceSpec")
    func testLegacySurfaceSpecSynthesisAndTolerantDecoding() throws {
        // Legacy liquidGlass v1 pack
        let v1Glass = PurahThemePack(
            schemaVersion: 1,
            id: "legacy-glass",
            name: "Legacy Glass",
            materialPreset: .liquidGlass,
            borderStyle: .refractiveDoubleRim,
            typographyStyle: .rounded,
            podAccentPolicy: .perPod,
            dark: variant(),
            light: nil
        )
        #expect(v1Glass.surfaceSpec == nil)
        let glassSpec = v1Glass.resolvedSurfaceSpec()
        #expect(glassSpec.backdropMode == .hudGlass)
        #expect(glassSpec.hudPillElevated)
        #expect(glassSpec.recessedFillStyle == .darkenedCutout)

        // Legacy neumorphicSoft v2 pack
        let v2Pillow = PurahThemePack(
            schemaVersion: 2,
            id: "legacy-pillow",
            name: "Legacy Pillow",
            materialPreset: .neumorphicSoft,
            borderStyle: .neumorphicExtruded,
            typographyStyle: .rounded,
            podAccentPolicy: .perPod,
            dark: variant(),
            light: nil
        )
        let pillowSpec = v2Pillow.resolvedSurfaceSpec()
        #expect(pillowSpec.recessedFillStyle == .tintedSameSurface)
        #expect(pillowSpec.cardOuterShadows.count == 2)
        #expect(pillowSpec.wellInnerShadows.count == 2)
        #expect(pillowSpec.cardStrokes.first?.gradientMode == .diagonalPillow)

        // Legacy runeAccent v2 pack automatically binds purah.sheikah-runes
        let v2Rune = PurahThemePack(
            schemaVersion: 2,
            id: "legacy-rune",
            name: "Legacy Rune",
            materialPreset: .slateNeon,
            borderStyle: .runeAccent,
            typographyStyle: .monospaced,
            podAccentPolicy: .perPod,
            dark: variant(),
            light: nil
        )
        let runeSpec = v2Rune.resolvedSurfaceSpec()
        #expect(runeSpec.renderer?.rendererId == "purah.sheikah-runes")
        #expect(runeSpec.texture.generator == .cellularEtch)

        // Tolerant decoding of unknown enum cases inside surfaceSpec
        let futureSpecJSON = """
        {
          "backdropMode": "holoDeck",
          "recessedFillStyle": "quantumCutout",
          "texture": {"generator": "perlin4D", "blendMode": "hyperBurn", "intensity": 1.8, "scale": 9.0},
          "drawerOuterShadows": [{"colorRole": "unknownRole", "opacity": 2.0, "radius": -5, "x": 1, "y": 2}],
          "drawerStrokes": [{"colorRole": "unknownStroke", "gradientMode": "hyperGrad", "width": 1.5, "dashPattern": [4, -1, 2]}],
          "renderer": {"rendererId": "com.example.custom", "chromeModes": {"drawerContainer": "replaceStroke", "railBar": "unknownMode"}, "params": {"ink": "rough"}}
        }
        """
        let decodedSpec = try JSONDecoder().decode(PurahThemeSurfaceSpec.self, from: Data(futureSpecJSON.utf8))
        #expect(decodedSpec.backdropMode == .hudGlass)
        #expect(decodedSpec.recessedFillStyle == .darkenedCutout)
        #expect(decodedSpec.texture.generator == .none)
        #expect(decodedSpec.texture.blendMode == .overlay)
        #expect(decodedSpec.texture.intensity == 1.0)
        #expect(decodedSpec.texture.scale == 2.0)
        #expect(decodedSpec.drawerOuterShadows.first?.colorRole == .ambientDark)
        #expect(decodedSpec.drawerOuterShadows.first?.opacity == 1.0)
        #expect(decodedSpec.drawerOuterShadows.first?.radius == 0)
        #expect(decodedSpec.drawerStrokes.first?.colorRole == .border)
        #expect(decodedSpec.drawerStrokes.first?.gradientMode == .uniform)
        #expect(decodedSpec.drawerStrokes.first?.dashPattern == [4, 2])
        #expect(decodedSpec.renderer?.chromeMode(for: .drawerContainer) == .replaceStroke)
        #expect(decodedSpec.renderer?.chromeMode(for: .railBar) == .augment)
    }

    @Test("User overrides scale PurahThemeSurfaceSpec consistently across direct and store-applied paths")
    func testSurfaceSpecOverrideScaling() {
        let base = BuiltInThemePacks.liquidNative
        let override = PurahThemeUserOverride(values: [
            .grainIntensity: 0.45,
            .topLightSheenStrength: 0.88,
            .elevatedSpecularStrength: 0.36,
            .recessedInnerShadowStrength: 0.84,
            .borderWidth: 1.6
        ])

        let directSpec = base.resolvedSurfaceSpec(override: override)
        let appliedPack = override.applying(to: base)
        let appliedSpec = appliedPack.resolvedSurfaceSpec()

        #expect(directSpec == appliedSpec)
        #expect(directSpec.texture.intensity == 0.45)
        // Liquid Native starts with generator == .none; raising grainIntensity activates anisotropicLinear
        #expect(directSpec.texture.generator == .anisotropicLinear)
        #expect(directSpec.topLightSheenStrength == 0.88)

        // Elevated specular scaled from 0.72 -> 0.36 (0.5x)
        let baseCardSpec = base.resolvedSurfaceSpec().cardStrokes.first { $0.gradientMode == .topDownSpecular }!
        let scaledCardSpec = directSpec.cardStrokes.first { $0.gradientMode == .topDownSpecular }!
        #expect(abs(scaledCardSpec.primaryOpacity - (baseCardSpec.primaryOpacity * 0.5)) < 0.001)

        // Recessed shadow scaled from 0.42 -> 0.84 (2.0x)
        let baseWellShadow = base.resolvedSurfaceSpec().wellInnerShadows[0].opacity
        let scaledWellShadow = directSpec.wellInnerShadows[0].opacity
        #expect(abs(scaledWellShadow - min(1.0, baseWellShadow * 2.0)) < 0.001)

        // Border width scaled from 0.8 -> 1.6 (2.0x)
        let scaledDrawerBorder = directSpec.drawerStrokes.first { $0.colorRole == .border }!
        #expect(abs(scaledDrawerBorder.width - 1.6) < 0.001)

        // Zeroing specular suppresses specular opacity cleanly
        let zeroSpec = BuiltInThemePacks.tactileStudio.resolvedSurfaceSpec(
            override: PurahThemeUserOverride(values: [.elevatedSpecularStrength: 0.0])
        )
        let pillowSpecularShadow = zeroSpec.cardOuterShadows.first { $0.colorRole == .specularLight }!
        #expect(pillowSpecularShadow.opacity == 0.0)
    }

    @Test("ThemePackStore loads .purahtheme directory bundles, resolves assets safely, and rejects traversal/symlinks")
    func testDirectoryBundleLoadingAndSecurity() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_bundles"))
        let rootDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeTests", isDirectory: true)
            .appendingPathComponent(TestDefaults.uniqueName("bundles"), isDirectory: true)
        try? FileManager.default.removeItem(at: rootDir)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let themesDir = rootDir.appendingPathComponent("Themes", isDirectory: true)
        try FileManager.default.createDirectory(at: themesDir, withIntermediateDirectories: true)

        // External secret file outside the bundle to test symlink & traversal escapes
        let outsideSecret = rootDir.appendingPathComponent("secret.txt")
        try Data("top-secret".utf8).write(to: outsideSecret)

        // 1. Flat .purahtheme JSON file
        let flatPack = pack(id: "com.example.flat", name: "Flat Theme", dark: variant(), light: nil)
        try JSONEncoder().encode(flatPack).write(to: themesDir.appendingPathComponent("flat.purahtheme"))

        // 2. Directory .purahtheme/ bundle with theme.json, textures/, fonts/, and an escaping symlink
        let bundleDir = themesDir.appendingPathComponent("custom-studio.purahtheme", isDirectory: true)
        let texturesDir = bundleDir.appendingPathComponent("textures", isDirectory: true)
        let fontsDir = bundleDir.appendingPathComponent("fonts", isDirectory: true)
        try FileManager.default.createDirectory(at: texturesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fontsDir, withIntermediateDirectories: true)

        let textureFile = texturesDir.appendingPathComponent("grain.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: textureFile)
        let fontFile = fontsDir.appendingPathComponent("Custom.otf")
        try Data("fake-font".utf8).write(to: fontFile)

        // Escaping file symlink and escaping directory symlink inside bundle
        let escapingFileLink = texturesDir.appendingPathComponent("escape.png")
        try FileManager.default.createSymbolicLink(at: escapingFileLink, withDestinationURL: outsideSecret)
        let escapingDirLink = bundleDir.appendingPathComponent("escapeDir")
        try FileManager.default.createSymbolicLink(at: escapingDirLink, withDestinationURL: rootDir)

        var bundleSpec = PurahThemeSurfaceSpec.synthesized(
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            geometry: PurahThemeGeometry(),
            physics: .defaultPhysics(for: .mattePaper)
        )
        bundleSpec.texture.assetRelativePath = "textures/grain.png"

        let bundlePack = PurahThemePack(
            schemaVersion: 2,
            id: "com.example.bundled",
            name: "Bundled Theme",
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            typographyStyle: .serif,
            podAccentPolicy: .perPod,
            surfaceSpec: bundleSpec,
            bundledFonts: ["fonts/Custom.otf"],
            dark: variant(),
            light: variant(surface: "#FAF7F0")
        )
        try JSONEncoder().encode(bundlePack).write(to: bundleDir.appendingPathComponent("theme.json"))

        // Use the isolated convenience initializer (directoryURL:userDefaults:)
        let store = ThemePackStore(directoryURL: themesDir, userDefaults: defaults)
        #expect(Set(store.importedPacks.map(\.id)) == ["com.example.flat", "com.example.bundled"])

        // Flat file has no bundle directory; directory bundle has canonical URL
        #expect(store.bundleDirectoryURL(for: "com.example.flat") == nil)
        #expect(store.bundleDirectoryURL(for: ThemePackStore.liquidNativeId) == nil)
        #expect(store.bundleDirectoryURL(for: "com.example.bundled") != nil)

        // Valid relative bundle assets resolve cleanly
        let resolvedTexture = store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures/grain.png")
        #expect(resolvedTexture == textureFile.resolvingSymlinksInPath().standardizedFileURL)
        let resolvedFont = store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "fonts/Custom.otf")
        #expect(resolvedFont == fontFile.resolvingSymlinksInPath().standardizedFileURL)

        // Security checks: absolute paths, .. traversal, backslashes, NUL, directories, and escaping symlinks MUST return nil
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "/etc/passwd") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: outsideSecret.path) == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "~/secret.txt") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "../secret.txt") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures/../../secret.txt") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "./textures/grain.png") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures//grain.png") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures\\grain.png") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures/grain.png\0") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures/missing.png") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "textures/escape.png") == nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.bundled", relativePath: "escapeDir/secret.txt") == nil)

        // Importing a bundle containing an escaping symlink is rejected
        #expect(throws: ThemePackStoreError.unsafeBundlePath) {
            try store.importThemeBundle(from: bundleDir)
        }

        // Manifest validation rejects unsafe paths in assetRelativePath / bundledFonts and invalid customHex
        var badPathSpec = bundleSpec
        badPathSpec.texture.assetRelativePath = "../secret.txt"
        let badPathPack = PurahThemePack(
            id: "com.example.badpath",
            name: "Bad Path",
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            typographyStyle: .sans,
            podAccentPolicy: .perPod,
            surfaceSpec: badPathSpec,
            dark: variant(),
            light: nil
        )
        #expect(throws: ThemePackStoreError.unsafeBundlePath) {
            try store.importThemePack(from: JSONEncoder().encode(badPathPack))
        }

        var badHexSpec = PurahThemeSurfaceSpec()
        badHexSpec.drawerStrokes = [PurahStrokePassSpec(colorRole: .customHex, customHex: "not-a-hex")]
        let badHexPack = PurahThemePack(
            id: "com.example.badhex",
            name: "Bad Hex",
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            typographyStyle: .sans,
            podAccentPolicy: .perPod,
            surfaceSpec: badHexSpec,
            dark: variant(),
            light: nil
        )
        #expect(throws: ThemePackStoreError.invalidHexColor) {
            try store.importThemePack(from: JSONEncoder().encode(badHexPack))
        }

        // Deleting a directory bundle removes it from disk and clears bundleDirectoryURL
        try store.deleteImportedThemePack(id: "com.example.bundled")
        #expect(!FileManager.default.fileExists(atPath: bundleDir.path))
        #expect(store.bundleDirectoryURL(for: "com.example.bundled") == nil)
    }

    @Test("ThemePackStore imports clean directory bundles and rejects oversized bundles")
    func testDirectoryBundleImportAndSizeCap() throws {
        let defaults = TestDefaults.make(TestDefaults.uniqueName("theme_bundle_import"))
        let rootDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("PurahThemeTests", isDirectory: true)
            .appendingPathComponent(TestDefaults.uniqueName("bundle-import"), isDirectory: true)
        try? FileManager.default.removeItem(at: rootDir)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let themesDir = rootDir.appendingPathComponent("Themes", isDirectory: true)
        let sourceBundle = rootDir.appendingPathComponent("staging.purahtheme", isDirectory: true)
        let texturesDir = sourceBundle.appendingPathComponent("textures", isDirectory: true)
        try FileManager.default.createDirectory(at: texturesDir, withIntermediateDirectories: true)
        try Data("paper-tile".utf8).write(to: texturesDir.appendingPathComponent("tile.png"))

        let cleanPack = PurahThemePack(
            id: "com.example.clean-bundle",
            name: "Clean Bundle",
            materialPreset: .mattePaper,
            borderStyle: .bevelTactile,
            typographyStyle: .serif,
            podAccentPolicy: .perPod,
            surfaceSpec: PurahThemeSurfaceSpec(
                backdropMode: .opaqueMatte,
                texture: PurahSurfaceTextureSpec(generator: .organicFiber, assetRelativePath: "textures/tile.png", intensity: 0.4, scale: 1.0, blendMode: .multiply)
            ),
            dark: variant(),
            light: nil
        )
        try JSONEncoder().encode(cleanPack).write(to: sourceBundle.appendingPathComponent("theme.json"))

        let store = ThemePackStore(directoryURL: themesDir, userDefaults: defaults)
        let imported = try store.importThemeBundle(from: sourceBundle)
        #expect(imported.id == "com.example.clean-bundle")
        #expect(store.bundleDirectoryURL(for: "com.example.clean-bundle") != nil)
        #expect(store.resolveBundleAssetURL(themeId: "com.example.clean-bundle", relativePath: "textures/tile.png") != nil)

        // Oversized bundle (> maxThemeBundleBytes) is rejected on import and skipped on reload
        let hugeBundle = rootDir.appendingPathComponent("huge.purahtheme", isDirectory: true)
        try FileManager.default.createDirectory(at: hugeBundle, withIntermediateDirectories: true)
        let hugePack = pack(id: "com.example.huge", name: "Huge", dark: variant(), light: nil)
        try JSONEncoder().encode(hugePack).write(to: hugeBundle.appendingPathComponent("theme.json"))
        let bigBlob = Data(repeating: 0x41, count: ThemePackStore.maxThemeBundleBytes + 1024)
        try bigBlob.write(to: hugeBundle.appendingPathComponent("blob.bin"))

        #expect(throws: ThemePackStoreError.bundleTooLarge) {
            try store.importThemeBundle(from: hugeBundle)
        }

        let hugeInThemes = themesDir.appendingPathComponent("huge-direct.purahtheme", isDirectory: true)
        try FileManager.default.copyItem(at: hugeBundle, to: hugeInThemes)
        store.reloadImportedThemes()
        #expect(!store.importedPacks.contains { $0.id == "com.example.huge" })
    }
}
