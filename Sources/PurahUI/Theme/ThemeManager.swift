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
    @ObservationIgnored private var tokenCache: (
        revision: UInt64,
        dark: PurahSurfaceTokens,
        light: PurahSurfaceTokens
    )?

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
        PurahFontResolver.registerBundledFontsIfNeeded(for: self.packStore.activeThemePack, store: self.packStore)
        restoreImportedThemeRenderers()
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

    public func surfaceTokens(for colorScheme: ColorScheme) -> PurahSurfaceTokens {
        let revision = packStore.stateRevision
        if let cached = tokenCache, cached.revision == revision {
            return colorScheme == .dark ? cached.dark : cached.light
        }
        let dark = PurahSurfaceTokens(themePack: activeThemePack, colorScheme: .dark)
        let light = PurahSurfaceTokens(themePack: activeThemePack, colorScheme: .light)
        tokenCache = (revision, dark, light)
        return colorScheme == .dark ? dark : light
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

    public enum ImportConsentError: LocalizedError, Equatable, Sendable {
        case consentRequired(String)

        public var errorDescription: String? {
            switch self {
            case .consentRequired(let name):
                return "Explicit user security consent is required before compiling or loading Track 2 native theme '\(name)'."
            }
        }
    }

    /// Returns `true` when `bundleURL` contains a Track 2 native `renderer.dylib`
    /// that would execute native code via `dlopen`.
    public static func isTrack2ThemeBundle(at bundleURL: URL) -> Bool {
        let canonical = bundleURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonical.path, isDirectory: &isDir),
              isDir.boolValue else {
            return false
        }
        let rendererURL = canonical.appendingPathComponent(PurahThemeABI.bundleRendererFilename)
        return FileManager.default.fileExists(atPath: rendererURL.path)
    }

    /// Static pre-consent metadata inspection for a Track 2 `.purahtheme` bundle
    /// containing `renderer.dylib` (never executes `dlopen`).
    public static func inspectStaticReviewRequest(
        forThemeBundleAt bundleURL: URL
    ) -> ExternalExecutionReviewRequest {
        ExternalExecutionPreConsentInspector.inspectTrack2ThemeBundle(at: bundleURL)
    }

    /// Static pre-consent metadata inspection for a Track 2 Swift Theme package
    /// (never executes `swift build` or `dlopen`).
    public static func inspectStaticReviewRequest(
        forThemePackageAt packageDir: URL
    ) -> ExternalExecutionReviewRequest {
        ExternalExecutionPreConsentInspector.inspectTrack2ThemePackage(at: packageDir)
    }

    @discardableResult
    public func importThemePack(from data: Data) throws -> PurahThemePack {
        try packStore.importThemePack(from: data)
    }

    /// Imports a `.purahtheme` directory bundle.
    ///
    /// Track 1 declarative bundles (no `renderer.dylib`) import immediately.
    /// Track 2 bundles carrying `renderer.dylib` require `userConsentedToNativeCode == true`
    /// (granted via `SecurityConfirmationSheet`), failing closed with
    /// `ImportConsentError.consentRequired` before copying or `dlopen`-ing.
    @discardableResult
    public func importThemeBundle(
        from bundleURL: URL,
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared,
        userConsentedToNativeCode: Bool = false
    ) throws -> PurahThemePack {
        if Self.isTrack2ThemeBundle(at: bundleURL), !userConsentedToNativeCode {
            throw ImportConsentError.consentRequired(bundleURL.lastPathComponent)
        }
        let existingThemeIds = Set(packStore.importedPacks.map(\.id))
        let canonicalSource = bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let pack = try packStore.importThemeBundle(from: bundleURL)
        let installedBundleURL = packStore.bundleDirectoryURL(for: pack.id)
        let canonicalDestination = installedBundleURL?
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let shouldRollbackOnFailure = !existingThemeIds.contains(pack.id)
            && canonicalSource != canonicalDestination
        PurahFontResolver.registerBundledFontsIfNeeded(for: pack, store: packStore)
        if let dylibURL = packStore.resolveBundleAssetURL(
            themeId: pack.id,
            relativePath: PurahThemeABI.bundleRendererFilename
        ) {
            guard userConsentedToNativeCode else {
                if let installedBundleURL {
                    PurahMaterialTextureCache.shared.invalidateBundledAssets(for: installedBundleURL)
                }
                if shouldRollbackOnFailure {
                    try? packStore.deleteImportedThemePack(id: pack.id)
                }
                throw ImportConsentError.consentRequired(bundleURL.lastPathComponent)
            }
            do {
                try loader.loadAndRegisterRenderer(from: dylibURL, registry: registry)
            } catch let error as ThemeDynamicLoadError {
                if let installedBundleURL {
                    PurahMaterialTextureCache.shared.invalidateBundledAssets(for: installedBundleURL)
                }
                if case .restartRequired = error {
                    throw error
                }
                if shouldRollbackOnFailure {
                    try? packStore.deleteImportedThemePack(id: pack.id)
                }
                throw error
            } catch {
                if let installedBundleURL {
                    PurahMaterialTextureCache.shared.invalidateBundledAssets(for: installedBundleURL)
                }
                if shouldRollbackOnFailure {
                    try? packStore.deleteImportedThemePack(id: pack.id)
                }
                throw error
            }
        }
        if let installedBundleURL {
            PurahMaterialTextureCache.shared.invalidateBundledAssets(for: installedBundleURL)
        }
        if activeThemePackId == pack.id {
            refreshThemeDependentViews()
        }
        return pack
    }

    /// Consent-gated Track 2 theme bundle import: inspects static metadata and
    /// presents `SecurityConfirmationSheet` BEFORE copying or `dlopen`-ing
    /// `renderer.dylib`. Track 1 declarative bundles import without prompting.
    @discardableResult
    public func importThemeBundleWithConsent(
        from bundleURL: URL,
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared,
        requestConsent: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)? = nil
    ) async throws -> PurahThemePack {
        guard Self.isTrack2ThemeBundle(at: bundleURL) else {
            return try importThemeBundle(
                from: bundleURL,
                loader: loader,
                registry: registry,
                userConsentedToNativeCode: false
            )
        }
        let review = Self.inspectStaticReviewRequest(forThemeBundleAt: bundleURL)
        let approved: Bool
        if let requestConsent {
            approved = await requestConsent(review)
        } else {
            approved = await ExternalPluginWorkflowCoordinator.presentModalSecurityConfirmation(for: review)
        }
        guard approved else {
            throw ImportConsentError.consentRequired(bundleURL.lastPathComponent)
        }
        return try importThemeBundle(
            from: bundleURL,
            loader: loader,
            registry: registry,
            userConsentedToNativeCode: true
        )
    }

    /// Static pre-consent gated Track 2 Swift Theme package compilation & install.
    /// Inspects static metadata and requires explicit user consent via
    /// `SecurityConfirmationSheet` BEFORE running `swift build` or `dlopen`.
    @discardableResult
    public func importThemePackage(
        from packageDir: URL,
        configuration: String = "release",
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared,
        disableSandbox: Bool = false,
        requestConsent: (@MainActor (ExternalExecutionReviewRequest) async -> Bool)? = nil
    ) async throws -> PurahThemePack {
        let review = Self.inspectStaticReviewRequest(forThemePackageAt: packageDir)
        let approved: Bool
        if let requestConsent {
            approved = await requestConsent(review)
        } else {
            approved = await ExternalPluginWorkflowCoordinator.presentModalSecurityConfirmation(for: review)
        }
        guard approved else {
            throw ImportConsentError.consentRequired(packageDir.lastPathComponent)
        }
        let (pack, _) = try await ThemeJITCompiler.shared.compileAndInstallThemePackage(
            packageDir: packageDir,
            into: packStore,
            loader: loader,
            registry: registry,
            configuration: configuration,
            disableSandbox: disableSandbox
        )
        PurahFontResolver.registerBundledFontsIfNeeded(for: pack, store: packStore)
        if activeThemePackId == pack.id {
            refreshThemeDependentViews()
        }
        return pack
    }

    public func restoreImportedThemeRenderers(
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared
    ) {
        for pack in packStore.importedPacks {
            guard let dylibURL = packStore.resolveBundleAssetURL(
                themeId: pack.id,
                relativePath: PurahThemeABI.bundleRendererFilename
            ) else {
                continue
            }
            do {
                try loader.loadAndRegisterRenderer(from: dylibURL, registry: registry)
            } catch {
                DiagnosticLogger.shared.warn(
                    "Theme",
                    "Failed to restore renderer.dylib for theme '\(pack.id)': \(error.localizedDescription)"
                )
            }
        }
    }

    public func hasCustomRenderer(
        for pack: PurahThemePack,
        registry: ThemeRendererRegistry = .shared
    ) -> Bool {
        guard let rendererId = pack.resolvedSurfaceSpec().renderer?.rendererId,
              !rendererId.isEmpty else {
            return false
        }
        return registry.renderer(for: rendererId) != nil
    }

    public func exportThemePack(id: String) throws -> Data {
        try packStore.exportThemePack(id: id)
    }

    public func deleteImportedThemePack(
        id: String,
        loader: ThemeDynamicLoader = .shared,
        registry: ThemeRendererRegistry = .shared
    ) throws {
        let existingPack = packStore.rawPack(for: id)
        let existingDylibURL = packStore.resolveBundleAssetURL(
            themeId: id,
            relativePath: PurahThemeABI.bundleRendererFilename
        )
        let existingBundleURL = packStore.bundleDirectoryURL(for: id)
        var candidateRendererIds = Set<String>()
        if let boundId = existingPack?.surfaceSpec?.renderer?.rendererId, !boundId.isEmpty {
            candidateRendererIds.insert(boundId)
        }
        if let dylibPath = existingDylibURL?.path,
           let loadedId = loader.rendererId(forBundleDylibPath: dylibPath) {
            candidateRendererIds.insert(loadedId)
        }

        try packStore.deleteImportedThemePack(id: id)

        let remainingRendererIds = Set(
            packStore.allPacks.compactMap { $0.resolvedSurfaceSpec().renderer?.rendererId }
        )
        for rendererId in candidateRendererIds {
            guard !registry.isBuiltInRenderer(id: rendererId),
                  !remainingRendererIds.contains(rendererId) else {
                continue
            }
            loader.unloadRenderer(id: rendererId, registry: registry)
        }
        if let existingBundleURL {
            PurahMaterialTextureCache.shared.invalidateBundledAssets(for: existingBundleURL)
        }

        if activeThemePackId == id {
            activeThemePackId = ThemePackStore.liquidNativeId
        }
    }

    public func reloadFromDefaults() {
        packStore.reloadPreferencesFromDefaults()
        restoreImportedThemeRenderers()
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
        let activePack = activeThemePack
        PurahFontResolver.registerBundledFontsIfNeeded(for: activePack, store: packStore)
        palette = ThemePalette.palette(for: currentStyle, themePack: activePack)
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
