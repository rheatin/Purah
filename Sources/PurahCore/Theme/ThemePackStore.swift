import Foundation
import Observation

public enum ThemePackStoreError: LocalizedError, Equatable, Sendable {
    case invalidJSON
    case emptyIdentifier
    case emptyName
    case missingVariants
    case cannotShadowBuiltIn
    case notFound
    case invalidHexColor
    case bundleTooLarge
    case invalidBundleStructure
    case unsafeBundlePath

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "The theme pack could not be read."
        case .emptyIdentifier: return "A theme pack must have a non-empty identifier."
        case .emptyName: return "A theme pack must have a non-empty name."
        case .missingVariants: return "A theme pack must define at least one appearance variant."
        case .cannotShadowBuiltIn: return "An imported theme cannot shadow a built-in theme."
        case .notFound: return "The requested theme pack was not found."
        case .invalidHexColor: return "The theme pack contains an invalid hex color."
        case .bundleTooLarge: return "The theme bundle exceeds the maximum allowed size."
        case .invalidBundleStructure: return "The theme bundle is missing a valid theme.json manifest."
        case .unsafeBundlePath: return "The theme bundle contains an unsafe or escaping file path."
        }
    }
}

@MainActor
@Observable
public final class ThemePackStore: Sendable {
    public static let defaultThemesDirectory: URL = URL(
        fileURLWithPath: NSSearchPathForDirectoriesInDomains(
            .applicationSupportDirectory,
            .userDomainMask,
            true
        ).first ?? NSHomeDirectory()
    ).appendingPathComponent("Purah/Themes", isDirectory: true)

    private static var isRunningTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || CommandLine.arguments.contains { $0.contains("swiftpm-testing-helper") || $0.contains("xctest") }
    }

    public static let shared: ThemePackStore = {
        if isRunningTests {
            let suffix = UUID().uuidString
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("purah_themepacks_test_\(suffix)", isDirectory: true)
            let suiteName = "com.purah.tests.themepack.\(suffix)"
            let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? .standard
            isolatedDefaults.removePersistentDomain(forName: suiteName)
            return ThemePackStore(
                themesDirectory: tempDir,
                defaults: isolatedDefaults
            )
        }
        return ThemePackStore(
            themesDirectory: defaultThemesDirectory,
            defaults: .standard
        )
    }()

    public static let activeThemePackIdKey = "purah.activeThemePackId"
    public static let forceMonochromePodsKey = "purah.forceMonochromePods"
    public static let themePackOverridesKey = "purah.themePackOverrides"
    public static let liquidNativeId = "liquid-native"
    public static let maxThemePackBytes = 2_000_000
    public static let maxThemeBundleBytes = 20_000_000
    public static let maxThemeBundleFileCount = 64
    public static let bundleManifestFilename = "theme.json"
    private static let fileExtension = "purahtheme"

    public private(set) var importedPacks: [PurahThemePack] = [] {
        didSet { cachedSortedPacks = nil }
    }
    public private(set) var overridesByThemeId: [String: PurahThemeUserOverride] = [:]
    public var activeThemePackId: String
    public var forceMonochromePods: Bool
    public private(set) var stateRevision: UInt64 = 0

    @ObservationIgnored public let themesDirectory: URL
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var cachedSortedPacks: [PurahThemePack]?
    @ObservationIgnored private var bundleDirectoriesByThemeId: [String: URL] = [:]
    @ObservationIgnored private var itemURLsByThemeId: [String: URL] = [:]
    @ObservationIgnored private var resolvedPacks: [String: PurahThemePack] = [:]

    public init(
        themesDirectory: URL,
        defaults: UserDefaults,
        initialImportedPacks: [PurahThemePack] = []
    ) {
        self.themesDirectory = themesDirectory
        self.userDefaults = defaults
        self.importedPacks = initialImportedPacks
        self.activeThemePackId = defaults.string(forKey: Self.activeThemePackIdKey) ?? Self.liquidNativeId
        self.forceMonochromePods = defaults.bool(forKey: Self.forceMonochromePodsKey)
        self.overridesByThemeId = Self.loadOverrides(from: defaults)
        if initialImportedPacks.isEmpty {
            reloadImportedThemes()
        }
        normalizeActiveThemePackIdIfNeeded()
    }

    public convenience init(
        directoryURL: URL,
        userDefaults: UserDefaults,
        initialImportedPacks: [PurahThemePack] = []
    ) {
        self.init(
            themesDirectory: directoryURL,
            defaults: userDefaults,
            initialImportedPacks: initialImportedPacks
        )
    }

    public func bundleDirectoryURL(for themeId: String) -> URL? {
        bundleDirectoriesByThemeId[themeId]
    }

    /// Safely resolves a bundle-relative asset path (e.g. `textures/grain.png`, `fonts/custom.otf`,
    /// `renderer.dylib`) inside an imported `.purahtheme/` directory bundle.
    /// Strictly rejects absolute paths, `..` traversal, backslashes, NUL bytes, and any symlink
    /// that resolves outside the canonical bundle root.
    public func resolveBundleAssetURL(themeId: String, relativePath: String) -> URL? {
        guard let bundleDir = bundleDirectoryURL(for: themeId) else {
            return nil
        }
        return Self.safeResolveAssetURL(relativePath: relativePath, inside: bundleDir)
    }

    public static func isSafeRelativeBundlePath(_ relativePath: String) -> Bool {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == relativePath else { return false }
        guard !relativePath.contains("\0") else { return false }
        guard !relativePath.hasPrefix("/"), !relativePath.hasPrefix("~"), !relativePath.contains("\\") else {
            return false
        }
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return false }
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                return false
            }
        }
        return true
    }

    public static func safeResolveAssetURL(
        relativePath: String,
        inside bundleDirectory: URL,
        maxFileBytes: Int = ThemePackStore.maxThemeBundleBytes
    ) -> URL? {
        guard isSafeRelativeBundlePath(relativePath) else {
            return nil
        }
        let canonicalRoot = bundleDirectory.resolvingSymlinksInPath().standardizedFileURL
        var rootIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalRoot.path, isDirectory: &rootIsDir),
              rootIsDir.boolValue else {
            return nil
        }
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        var candidate = canonicalRoot
        for component in relativePath.split(separator: "/") {
            candidate.appendPathComponent(String(component), isDirectory: false)
        }

        // Verify the entry exists and is not a directory before/after symlink resolution.
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }

        let canonicalCandidate = candidate.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalCandidate.path.hasPrefix(rootPrefix),
              canonicalCandidate.path != canonicalRoot.path else {
            return nil
        }

        var canonicalIsDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalCandidate.path, isDirectory: &canonicalIsDir),
              !canonicalIsDir.boolValue else {
            return nil
        }

        if let values = try? canonicalCandidate.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) {
            if values.isRegularFile == false {
                return nil
            }
            if let fileSize = values.fileSize, fileSize > maxFileBytes {
                return nil
            }
        }

        return canonicalCandidate
    }

    public var allPacks: [PurahThemePack] {
        // Touch importedPacks so @Observable tracks mutations even on cache hits.
        let imported = importedPacks
        if let cached = cachedSortedPacks {
            return cached
        }
        let sorted = (BuiltInThemePacks.all + imported).sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        cachedSortedPacks = sorted
        return sorted
    }

    public func rawPack(for id: String) -> PurahThemePack? {
        if let builtIn = BuiltInThemePacks.builtIn(id: id) {
            return builtIn
        }
        return importedPacks.first { $0.id == id }
    }

    public func resolvedPack(for id: String) -> PurahThemePack {
        _ = stateRevision
        if let cached = resolvedPacks[id] {
            return cached
        }
        let base = rawPack(for: id) ?? BuiltInThemePacks.liquidNative
        let resolved: PurahThemePack
        if let override = overridesByThemeId[base.id], !override.isEmpty {
            resolved = override.applying(to: base)
        } else {
            resolved = base
        }
        resolvedPacks[id] = resolved
        return resolved
    }

    public var activeThemePack: PurahThemePack {
        resolvedPack(for: activeThemePackId)
    }

    public func overrides(for themeId: String) -> PurahThemeUserOverride {
        overridesByThemeId[themeId] ?? PurahThemeUserOverride()
    }

    public func hasOverrides(for themeId: String) -> Bool {
        guard let entry = overridesByThemeId[themeId] else { return false }
        return !entry.isEmpty
    }

    public func overrideValue(for key: PurahThemeSettingKey, themeId: String, isDark: Bool) -> Double {
        let base = rawPack(for: themeId) ?? BuiltInThemePacks.liquidNative
        return overrides(for: themeId).value(for: key, in: base, isDark: isDark)
    }

    public func setOverride(_ value: Double?, for key: PurahThemeSettingKey, themeId: String) {
        var entry = overridesByThemeId[themeId] ?? PurahThemeUserOverride()
        if let value, value.isFinite {
            entry.values[key] = value
        } else {
            entry.values.removeValue(forKey: key)
        }
        if entry.isEmpty {
            overridesByThemeId.removeValue(forKey: themeId)
        } else {
            overridesByThemeId[themeId] = entry
        }
        persistOverrides()
        bumpStateRevision()
    }

    public func resetOverrides(for themeId: String) {
        guard overridesByThemeId.removeValue(forKey: themeId) != nil else { return }
        persistOverrides()
        bumpStateRevision()
    }

    private static func loadOverrides(from defaults: UserDefaults) -> [String: PurahThemeUserOverride] {
        guard let data = defaults.data(forKey: Self.themePackOverridesKey),
              let decoded = try? JSONDecoder().decode([String: PurahThemeUserOverride].self, from: data) else {
            return [:]
        }
        return decoded.filter { !$0.value.isEmpty }
    }

    private func persistOverrides() {
        let nonEmpty = overridesByThemeId.filter { !$0.value.isEmpty }
        if nonEmpty.isEmpty {
            userDefaults.removeObject(forKey: Self.themePackOverridesKey)
            return
        }
        if let data = try? JSONEncoder().encode(nonEmpty) {
            userDefaults.set(data, forKey: Self.themePackOverridesKey)
        }
    }

    private func bumpStateRevision() {
        stateRevision &+= 1
        resolvedPacks.removeAll()
    }

    public var effectivePodAccentPolicy: PurahPodAccentPolicy {
        forceMonochromePods ? .monochrome : activeThemePack.podAccentPolicy
    }

    public func importThemePack(from data: Data) throws -> PurahThemePack {
        guard data.count <= Self.maxThemePackBytes else {
            throw ThemePackStoreError.invalidJSON
        }
        let pack: PurahThemePack
        do {
            pack = try JSONDecoder().decode(PurahThemePack.self, from: data)
        } catch {
            throw ThemePackStoreError.invalidJSON
        }
        try validate(pack)
        let fileURL = sanitizedFileURL(for: pack.id)
        try FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
        if let existingURL = itemURLsByThemeId[pack.id], existingURL != fileURL {
            try? FileManager.default.removeItem(at: existingURL)
        }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), isDir.boolValue {
                try FileManager.default.removeItem(at: fileURL)
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = try encoder.encode(pack)
        try output.write(to: fileURL, options: .atomic)
        bundleDirectoriesByThemeId.removeValue(forKey: pack.id)
        itemURLsByThemeId[pack.id] = fileURL
        importedPacks.removeAll { $0.id == pack.id }
        importedPacks.append(pack)
        bumpStateRevision()
        return pack
    }

    public func importThemeBundle(from sourceBundleURL: URL) throws -> PurahThemePack {
        let canonicalSource = sourceBundleURL.resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalSource.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw ThemePackStoreError.invalidBundleStructure
        }

        try validateBundleDirectory(canonicalSource, rejectEscapingSymlinks: true)

        guard let manifestURL = Self.safeResolveAssetURL(
            relativePath: Self.bundleManifestFilename,
            inside: canonicalSource,
            maxFileBytes: Self.maxThemePackBytes
        ) else {
            throw ThemePackStoreError.invalidBundleStructure
        }

        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            throw ThemePackStoreError.invalidJSON
        }
        guard data.count <= Self.maxThemePackBytes else {
            throw ThemePackStoreError.bundleTooLarge
        }

        let pack: PurahThemePack
        do {
            pack = try JSONDecoder().decode(PurahThemePack.self, from: data)
        } catch {
            throw ThemePackStoreError.invalidJSON
        }
        try validate(pack)

        let destinationURL = sanitizedFileURL(for: pack.id)
        try FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)

        let canonicalDestination = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        if canonicalSource != canonicalDestination {
            if let existingURL = itemURLsByThemeId[pack.id],
               existingURL.resolvingSymlinksInPath().standardizedFileURL != canonicalDestination {
                try? FileManager.default.removeItem(at: existingURL)
            }
            try? FileManager.default.removeItem(at: destinationURL)
            try FileManager.default.copyItem(at: canonicalSource, to: destinationURL)
        }

        let installedCanonical = destinationURL.resolvingSymlinksInPath().standardizedFileURL
        bundleDirectoriesByThemeId[pack.id] = installedCanonical
        itemURLsByThemeId[pack.id] = destinationURL
        importedPacks.removeAll { $0.id == pack.id }
        importedPacks.append(pack)
        bumpStateRevision()
        return pack
    }

    public func exportThemePack(id: String) throws -> Data {
        guard let pack = allPacks.first(where: { $0.id == id }) else {
            throw ThemePackStoreError.notFound
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(pack)
    }

    public func deleteImportedThemePack(id: String) throws {
        guard !BuiltInThemePacks.builtInIDs.contains(id) else {
            throw ThemePackStoreError.cannotShadowBuiltIn
        }
        guard let pack = importedPacks.first(where: { $0.id == id }) else {
            throw ThemePackStoreError.notFound
        }
        let targetURL = itemURLsByThemeId[pack.id] ?? sanitizedFileURL(for: pack.id)
        do {
            try FileManager.default.removeItem(at: targetURL)
        } catch CocoaError.fileNoSuchFile {
            // A missing file is already the desired on-disk state.
        }
        let sanitizedURL = sanitizedFileURL(for: pack.id)
        if sanitizedURL != targetURL {
            try? FileManager.default.removeItem(at: sanitizedURL)
        }
        bundleDirectoriesByThemeId.removeValue(forKey: id)
        itemURLsByThemeId.removeValue(forKey: id)
        importedPacks.removeAll { $0.id == id }
        resetOverrides(for: id)
        if activeThemePackId == id {
            setActiveThemePack(id: Self.liquidNativeId)
        }
        bumpStateRevision()
    }

    public func reloadImportedThemes() {
        defer { bumpStateRevision() }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: themesDirectory,
                includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey, .isSymbolicLinkKey]
            )
        } catch CocoaError.fileReadNoSuchFile {
            bundleDirectoriesByThemeId = [:]
            itemURLsByThemeId = [:]
            importedPacks = []
            return
        } catch {
            return
        }

        var seenIDs = Set<String>()
        var loadedBundles: [String: URL] = [:]
        var loadedItemURLs: [String: URL] = [:]
        var loadedPacks: [PurahThemePack] = []

        for entryURL in entries where entryURL.pathExtension.lowercased() == Self.fileExtension {
            let values = try? entryURL.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            let isDirectory = values?.isDirectory ?? false

            if isDirectory {
                guard let pack = loadDirectoryBundle(at: entryURL) else {
                    continue
                }
                guard !BuiltInThemePacks.builtInIDs.contains(pack.id),
                      seenIDs.insert(pack.id).inserted else {
                    continue
                }
                loadedBundles[pack.id] = entryURL.resolvingSymlinksInPath().standardizedFileURL
                loadedItemURLs[pack.id] = entryURL
                loadedPacks.append(pack)
            } else {
                if let fileSize = values?.fileSize,
                   fileSize > Self.maxThemePackBytes {
                    DiagnosticLogger.shared.warn("Theme", "Skipping oversized theme file (>2 MB): \(entryURL.lastPathComponent)")
                    continue
                }
                guard let data = try? Data(contentsOf: entryURL),
                      data.count <= Self.maxThemePackBytes,
                      let pack = try? JSONDecoder().decode(PurahThemePack.self, from: data) else {
                    continue
                }
                guard (try? validate(pack)) != nil,
                      !BuiltInThemePacks.builtInIDs.contains(pack.id),
                      seenIDs.insert(pack.id).inserted else {
                    continue
                }
                loadedItemURLs[pack.id] = entryURL
                loadedPacks.append(pack)
            }
        }

        bundleDirectoriesByThemeId = loadedBundles
        itemURLsByThemeId = loadedItemURLs
        importedPacks = loadedPacks
    }

    private func loadDirectoryBundle(at bundleURL: URL) -> PurahThemePack? {
        let canonicalBundle = bundleURL.resolvingSymlinksInPath().standardizedFileURL
        let canonicalThemesDirectory = themesDirectory.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalThemesDirectory.path
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard canonicalBundle.path == rootPath || canonicalBundle.path.hasPrefix(rootPrefix) else {
            DiagnosticLogger.shared.warn(
                "Theme",
                "Rejected theme bundle outside canonical directory: \(canonicalBundle.lastPathComponent)"
            )
            return nil
        }
        do {
            try validateBundleDirectory(canonicalBundle, rejectEscapingSymlinks: false)
        } catch {
            DiagnosticLogger.shared.warn("Theme", "Skipping invalid/oversized theme bundle \(bundleURL.lastPathComponent): \(error.localizedDescription)")
            return nil
        }

        guard let manifestURL = Self.safeResolveAssetURL(
            relativePath: Self.bundleManifestFilename,
            inside: canonicalBundle,
            maxFileBytes: Self.maxThemePackBytes
        ) else {
            return nil
        }
        guard let data = try? Data(contentsOf: manifestURL),
              data.count <= Self.maxThemePackBytes,
              let pack = try? JSONDecoder().decode(PurahThemePack.self, from: data) else {
            return nil
        }
        guard (try? validate(pack)) != nil else {
            return nil
        }
        return pack
    }

    private func validateBundleDirectory(_ canonicalRoot: URL, rejectEscapingSymlinks: Bool) throws {
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: []
        ) else {
            throw ThemePackStoreError.invalidBundleStructure
        }

        var totalBytes = 0
        var fileCount = 0

        for case let itemURL as URL in enumerator {
            if itemURL.lastPathComponent == ".DS_Store" {
                continue
            }
            let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true {
                let resolvedTarget = itemURL.resolvingSymlinksInPath().standardizedFileURL
                if !resolvedTarget.path.hasPrefix(rootPrefix) {
                    if rejectEscapingSymlinks {
                        throw ThemePackStoreError.unsafeBundlePath
                    }
                    continue
                }
            }
            if values?.isRegularFile == true && values?.isSymbolicLink != true {
                fileCount += 1
                if fileCount > Self.maxThemeBundleFileCount {
                    throw ThemePackStoreError.bundleTooLarge
                }
                totalBytes += values?.fileSize ?? 0
                if totalBytes > Self.maxThemeBundleBytes {
                    throw ThemePackStoreError.bundleTooLarge
                }
            }
        }
    }

    public func reloadPreferencesFromDefaults() {
        reloadImportedThemes()
        activeThemePackId = userDefaults.string(forKey: Self.activeThemePackIdKey) ?? Self.liquidNativeId
        forceMonochromePods = userDefaults.bool(forKey: Self.forceMonochromePodsKey)
        overridesByThemeId = Self.loadOverrides(from: userDefaults)
        normalizeActiveThemePackIdIfNeeded()
        bumpStateRevision()
    }

    private func normalizeActiveThemePackIdIfNeeded() {
        guard !allPacks.contains(where: { $0.id == activeThemePackId }) else { return }
        activeThemePackId = Self.liquidNativeId
        userDefaults.set(Self.liquidNativeId, forKey: Self.activeThemePackIdKey)
    }

    public func setActiveThemePack(id: String) {
        guard allPacks.contains(where: { $0.id == id }),
              activeThemePackId != id || userDefaults.string(forKey: Self.activeThemePackIdKey) != id else {
            return
        }
        activeThemePackId = id
        userDefaults.set(id, forKey: Self.activeThemePackIdKey)
        bumpStateRevision()
    }

    public func setForceMonochromePods(_ enabled: Bool) {
        guard forceMonochromePods != enabled else { return }
        forceMonochromePods = enabled
        userDefaults.set(enabled, forKey: Self.forceMonochromePodsKey)
        bumpStateRevision()
    }

    public func resolvedPodHex(
        for podId: String,
        isDark: Bool,
        userCustomHex: String?,
        manifestDefaultHex: String
    ) -> String {
        // Force-monochrome is an explicit global user override. Without it, an
        // explicit per-pod user color wins over theme policy/palette, then the
        // manifest supplies its last-resort default.
        let variant = activeThemePack.resolvedVariant(forDark: isDark)
        if !forceMonochromePods, let custom = userCustomHex, !custom.isEmpty {
            return custom
        }
        if forceMonochromePods || activeThemePack.podAccentPolicy == .monochrome {
            return variant.primaryAccentHex
        }
        return variant.podPalette[podId] ?? manifestDefaultHex
    }

    private func validate(_ pack: PurahThemePack) throws {
        guard !pack.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ThemePackStoreError.emptyIdentifier
        }
        guard !pack.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ThemePackStoreError.emptyName
        }
        guard pack.dark != nil || pack.light != nil else {
            throw ThemePackStoreError.missingVariants
        }
        guard !BuiltInThemePacks.builtInIDs.contains(pack.id) else {
            throw ThemePackStoreError.cannotShadowBuiltIn
        }
        guard validHexColors(in: pack) else {
            throw ThemePackStoreError.invalidHexColor
        }
        if let texturePath = pack.surfaceSpec?.texture.assetRelativePath,
           !Self.isSafeRelativeBundlePath(texturePath) {
            throw ThemePackStoreError.unsafeBundlePath
        }
        if let bundledFonts = pack.bundledFonts {
            for fontPath in bundledFonts where !Self.isSafeRelativeBundlePath(fontPath) {
                throw ThemePackStoreError.unsafeBundlePath
            }
        }
    }

    private func validHexColors(in pack: PurahThemePack) -> Bool {
        let variants = [pack.dark, pack.light].compactMap { $0 }
        let variantsValid = variants.allSatisfy { variant in
            let paletteHexes = [
                variant.surface0Hex, variant.surface1Hex, variant.surface2Hex, variant.surface3Hex, variant.surface4Hex,
                variant.drawerFillHex, variant.cardFillHex, variant.controlFillHex, variant.controlElevatedFillHex,
                variant.hairlineBorderHex, variant.specularBorderHex, variant.primaryInkHex, variant.secondaryInkHex,
                variant.primaryAccentHex, variant.warningAccentHex, variant.dangerAccentHex, variant.successAccentHex
            ]
            let terminalHexes = [variant.terminal.foregroundHex, variant.terminal.caretHex, variant.terminal.selectionHex]
            return (paletteHexes + terminalHexes + variant.terminal.ansi16Hex + variant.podPalette.values)
                .allSatisfy { HexColor.parse($0) != nil }
        }
        guard variantsValid else { return false }
        if let spec = pack.surfaceSpec {
            return spec.customHexColors.allSatisfy { HexColor.parse($0) != nil }
        }
        return true
    }

    private func sanitizedFileURL(for id: String) -> URL {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let sanitized = id.map { character -> String in
            let scalar = character.unicodeScalars.first!
            return allowed.contains(scalar) ? String(character) : "_"
        }.joined()
        return themesDirectory.appendingPathComponent("\(sanitized)-\(Self.fnv1aHash64(for: id)).\(Self.fileExtension)")
    }

    private static func fnv1aHash64(for value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
