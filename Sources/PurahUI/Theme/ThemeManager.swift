// Sources/PurahUI/Theme/ThemeManager.swift
import SwiftUI
import AppKit
import Observation
import PurahCore

@Observable
@MainActor
public final class ThemeManager {
    public static let shared = ThemeManager()

    public static let themeStyleKey = "purah.themeStyle"
    public static let appearanceModeKey = "purah.appearanceMode"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored public let packStore: ThemePackStore

    public var currentStyle: AppThemeStyle = .native {
        didSet {
            palette = ThemePalette.palette(for: currentStyle, themePack: activeThemePack)
            defaults.set(currentStyle.rawValue, forKey: Self.themeStyleKey)
        }
    }

    public var appearanceMode: AppAppearanceMode = .system {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
            applySystemAppearance()
        }
    }

    public var activeThemePackId: String {
        didSet {
            guard oldValue != activeThemePackId else { return }
            packStore.setActiveThemePack(id: activeThemePackId)
            palette = ThemePalette.palette(for: currentStyle, themePack: activeThemePack)
            applySystemAppearance()
            refreshThemeDependentViews()
        }
    }

    public var forceMonochromePods: Bool {
        get { packStore.forceMonochromePods }
        set {
            let oldValue = packStore.forceMonochromePods
            packStore.setForceMonochromePods(newValue)
            if oldValue != newValue {
                refreshThemeDependentViews()
            }
        }
    }

    public private(set) var palette: ThemePalette

    public init(
        defaults: UserDefaults = .standard,
        packStore injectedPackStore: ThemePackStore? = nil
    ) {
        self.defaults = defaults
        self.packStore = injectedPackStore ?? Self.makePackStore(defaults: defaults)
        self.activeThemePackId = self.packStore.activeThemePackId
        if let raw = defaults.string(forKey: Self.themeStyleKey),
           let savedStyle = AppThemeStyle(rawValue: raw) {
            self.currentStyle = savedStyle
            self.palette = ThemePalette.palette(for: savedStyle, themePack: self.packStore.activeThemePack)
        } else {
            self.currentStyle = .native
            self.palette = ThemePalette.palette(for: .native, themePack: self.packStore.activeThemePack)
        }
        if let rawMode = defaults.string(forKey: Self.appearanceModeKey),
           let savedMode = AppAppearanceMode(rawValue: rawMode) {
            self.appearanceMode = savedMode
        } else {
            self.appearanceMode = .system
        }
        applySystemAppearance()
        refreshThemeDependentViews()
    }

    /// Resolves the AppKit `NSAppearance` corresponding to `appearanceMode` (`nil` = follow macOS System),
    /// honoring `activeThemePack.fixedAppearanceMode` for single-mode theme packs.
    public var resolvedNSAppearance: NSAppearance? {
        if let fixed = activeThemePack.fixedAppearanceMode {
            return fixed == .dark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }
        switch appearanceMode {
        case .system: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }

    /// Resolves the effective SwiftUI `ColorScheme`, honoring single-mode theme locks first.
    public func effectiveColorScheme(fallback systemScheme: ColorScheme) -> ColorScheme {
        if let fixed = activeThemePack.fixedAppearanceMode {
            return fixed == .dark ? .dark : .light
        }
        switch appearanceMode {
        case .system: return systemScheme
        case .dark: return .dark
        case .light: return .light
        }
    }

    public var activeThemePack: PurahThemePack {
        packStore.activeThemePack
    }

    public func rawThemePack(for id: String) -> PurahThemePack? {
        packStore.rawPack(for: id)
    }

    public func resolvedThemePack(for id: String) -> PurahThemePack {
        packStore.resolvedPack(for: id)
    }

    public func overrideValue(
        for key: PurahThemeSettingKey,
        themeId: String? = nil,
        isDark: Bool
    ) -> Double {
        let targetId = themeId ?? activeThemePackId
        return packStore.overrideValue(for: key, themeId: targetId, isDark: isDark)
    }

    public func hasOverrides(for themeId: String? = nil) -> Bool {
        let targetId = themeId ?? activeThemePackId
        return packStore.hasOverrides(for: targetId)
    }

    public func setOverride(
        _ value: Double?,
        for key: PurahThemeSettingKey,
        themeId: String? = nil
    ) {
        let targetId = themeId ?? activeThemePackId
        packStore.setOverride(value, for: key, themeId: targetId)
        if targetId == activeThemePackId {
            refreshThemeDependentViews()
        }
    }

    public func resetOverrides(for themeId: String? = nil) {
        let targetId = themeId ?? activeThemePackId
        packStore.resetOverrides(for: targetId)
        if targetId == activeThemePackId {
            refreshThemeDependentViews()
        }
    }

    public var availableThemePacks: [PurahThemePack] {
        packStore.allPacks
    }

    public var importedThemePacks: [PurahThemePack] {
        packStore.importedPacks
    }

    public func selectThemePack(id: String) {
        guard packStore.allPacks.contains(where: { $0.id == id }) else { return }
        activeThemePackId = id
    }

    @discardableResult
    public func importThemePack(from data: Data) throws -> PurahThemePack {
        try packStore.importThemePack(from: data)
    }

    public func exportThemePack(id: String) throws -> Data {
        try packStore.exportThemePack(id: id)
    }

    public func deleteImportedThemePack(id: String) throws {
        try packStore.deleteImportedThemePack(id: id)
        if activeThemePackId == id {
            activeThemePackId = ThemePackStore.liquidNativeId
        }
    }

    public func reloadFromDefaults() {
        packStore.reloadPreferencesFromDefaults()
        activeThemePackId = packStore.activeThemePackId
        if let rawMode = defaults.string(forKey: Self.appearanceModeKey),
           let savedMode = AppAppearanceMode(rawValue: rawMode) {
            appearanceMode = savedMode
        } else {
            appearanceMode = .system
        }
        applySystemAppearance()
        refreshThemeDependentViews()
    }

    public func resolvedVariant(for colorScheme: ColorScheme) -> PurahThemeVariant {
        activeThemePack.resolvedVariant(forDark: colorScheme == .dark)
    }

    public func resolvedPodHex(
        for podId: String,
        store: PurahWorkspaceStore?,
        isDark: Bool
    ) -> String {
        packStore.resolvedPodHex(
            for: podId,
            isDark: isDark,
            userCustomHex: store?.customPodColors[podId],
            manifestDefaultHex: PluginRegistry.shared.catalogPlugin(for: podId)?.manifest.defaultColorHex
                ?? store?.pods.first(where: { $0.id == podId })?.defaultColorHex
                ?? "#00D1FF"
        )
    }

    /// Applies `appearanceMode` to `NSApp` and refreshes embedded terminal views so
    /// switching between System / Dark / Light takes effect across every rail & panel immediately.
    public func applySystemAppearance() {
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        guard let app = NSApp else { return }
        app.appearance = resolvedNSAppearance
        for tab in TerminalManager.shared.tabs {
            TerminalManager.shared.refreshAppearanceForEffectiveAppearance(of: tab.terminalView)
        }
    }

    private func refreshThemeDependentViews() {
        palette = ThemePalette.palette(for: currentStyle, themePack: activeThemePack)
        guard !PurahWorkspaceStore.isTestingEnvironment else { return }
        for tab in TerminalManager.shared.tabs {
            TerminalManager.shared.refreshAppearanceForEffectiveAppearance(of: tab.terminalView)
        }
    }

    private static func makePackStore(defaults: UserDefaults) -> ThemePackStore {
        if defaults === UserDefaults.standard {
            return ThemePackStore.shared
        }
        return ThemePackStore(
            themesDirectory: URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("PurahTests", isDirectory: true)
                .appendingPathComponent("Themes-\(UUID().uuidString)", isDirectory: true),
            defaults: defaults
        )
    }
}
