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

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "The theme pack could not be read."
        case .emptyIdentifier: return "A theme pack must have a non-empty identifier."
        case .emptyName: return "A theme pack must have a non-empty name."
        case .missingVariants: return "A theme pack must define at least one appearance variant."
        case .cannotShadowBuiltIn: return "An imported theme cannot shadow a built-in theme."
        case .notFound: return "The requested theme pack was not found."
        case .invalidHexColor: return "The theme pack contains an invalid hex color."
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
    private static let fileExtension = "purahtheme"

    public private(set) var importedPacks: [PurahThemePack] = [] {
        didSet { cachedSortedPacks = nil }
    }
    public private(set) var overridesByThemeId: [String: PurahThemeUserOverride] = [:]
    public var activeThemePackId: String
    public var forceMonochromePods: Bool

    @ObservationIgnored public let themesDirectory: URL
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private var cachedSortedPacks: [PurahThemePack]?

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
        let base = rawPack(for: id) ?? BuiltInThemePacks.liquidNative
        guard let override = overridesByThemeId[base.id], !override.isEmpty else {
            return base
        }
        return override.applying(to: base)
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
    }

    public func resetOverrides(for themeId: String) {
        guard overridesByThemeId.removeValue(forKey: themeId) != nil else { return }
        persistOverrides()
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let output = try encoder.encode(pack)
        try output.write(to: fileURL, options: .atomic)
        importedPacks.removeAll { $0.id == pack.id }
        importedPacks.append(pack)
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
        do {
            try FileManager.default.removeItem(at: sanitizedFileURL(for: pack.id))
        } catch CocoaError.fileNoSuchFile {
            // A missing file is already the desired on-disk state.
        }
        importedPacks.removeAll { $0.id == id }
        resetOverrides(for: id)
        if activeThemePackId == id {
            setActiveThemePack(id: Self.liquidNativeId)
        }
    }

    public func reloadImportedThemes() {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: themesDirectory,
                includingPropertiesForKeys: [.fileSizeKey]
            )
        } catch CocoaError.fileReadNoSuchFile {
            importedPacks = []
            return
        } catch {
            return
        }

        var seenIDs = Set<String>()
        importedPacks = files
            .filter { $0.pathExtension.lowercased() == Self.fileExtension }
            .compactMap { fileURL -> PurahThemePack? in
                if let fileSize = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   fileSize > Self.maxThemePackBytes {
                    DiagnosticLogger.shared.warn("Theme", "Skipping oversized theme file (>2 MB): \(fileURL.lastPathComponent)")
                    return nil
                }
                guard let data = try? Data(contentsOf: fileURL),
                      data.count <= Self.maxThemePackBytes,
                      let pack = try? JSONDecoder().decode(PurahThemePack.self, from: data) else {
                    return nil
                }
                guard (try? validate(pack)) != nil,
                      !BuiltInThemePacks.builtInIDs.contains(pack.id),
                      seenIDs.insert(pack.id).inserted else {
                    return nil
                }
                return pack
            }
    }

    public func reloadPreferencesFromDefaults() {
        reloadImportedThemes()
        activeThemePackId = userDefaults.string(forKey: Self.activeThemePackIdKey) ?? Self.liquidNativeId
        forceMonochromePods = userDefaults.bool(forKey: Self.forceMonochromePodsKey)
        overridesByThemeId = Self.loadOverrides(from: userDefaults)
        normalizeActiveThemePackIdIfNeeded()
    }

    private func normalizeActiveThemePackIdIfNeeded() {
        guard !allPacks.contains(where: { $0.id == activeThemePackId }) else { return }
        activeThemePackId = Self.liquidNativeId
        userDefaults.set(Self.liquidNativeId, forKey: Self.activeThemePackIdKey)
    }

    public func setActiveThemePack(id: String) {
        guard allPacks.contains(where: { $0.id == id }) else { return }
        activeThemePackId = id
        userDefaults.set(id, forKey: Self.activeThemePackIdKey)
    }

    public func setForceMonochromePods(_ enabled: Bool) {
        forceMonochromePods = enabled
        userDefaults.set(enabled, forKey: Self.forceMonochromePodsKey)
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
    }

    private func validHexColors(in pack: PurahThemePack) -> Bool {
        let variants = [pack.dark, pack.light].compactMap { $0 }
        return variants.allSatisfy { variant in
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
