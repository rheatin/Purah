// Sources/PurahCore/Storage/PurahConfigBackupManager.swift
import Foundation
import CoreGraphics

public enum PurahConfigValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case stringArray([String])
    case dataBase64(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "string":
            self = .string(try container.decode(String.self, forKey: .value))
        case "int":
            self = .int(try container.decode(Int.self, forKey: .value))
        case "double":
            self = .double(try container.decode(Double.self, forKey: .value))
        case "bool":
            self = .bool(try container.decode(Bool.self, forKey: .value))
        case "stringArray":
            self = .stringArray(try container.decode([String].self, forKey: .value))
        case "dataBase64":
            self = .dataBase64(try container.decode(String.self, forKey: .value))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown config value type: \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .string(let val):
            try container.encode("string", forKey: .type)
            try container.encode(val, forKey: .value)
        case .int(let val):
            try container.encode("int", forKey: .type)
            try container.encode(val, forKey: .value)
        case .double(let val):
            try container.encode("double", forKey: .type)
            try container.encode(val, forKey: .value)
        case .bool(let val):
            try container.encode("bool", forKey: .type)
            try container.encode(val, forKey: .value)
        case .stringArray(let val):
            try container.encode("stringArray", forKey: .type)
            try container.encode(val, forKey: .value)
        case .dataBase64(let val):
            try container.encode("dataBase64", forKey: .type)
            try container.encode(val, forKey: .value)
        }
    }
}

public struct PurahConfigurationBackup: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var appVersion: String
    public var exportedAt: Date
    public var settings: [String: PurahConfigValue]
    public let importedThemes: [PurahThemePack]?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, appVersion, exportedAt, settings, importedThemes
    }

    public init(
        schemaVersion: Int = 1,
        appVersion: String = "0.2.0",
        exportedAt: Date = Date(),
        settings: [String: PurahConfigValue] = [:],
        importedThemes: [PurahThemePack]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.settings = settings
        self.importedThemes = importedThemes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try container.decode(Int.self, forKey: .schemaVersion),
            appVersion: try container.decode(String.self, forKey: .appVersion),
            exportedAt: try container.decode(Date.self, forKey: .exportedAt),
            settings: try container.decode([String: PurahConfigValue].self, forKey: .settings),
            importedThemes: try container.decodeIfPresent([PurahThemePack].self, forKey: .importedThemes)
        )
    }
}

@MainActor
public enum PurahConfigBackupManager {
    /// Current backup schema. Older files remain importable; newer ones are
    /// rejected rather than partially applied.
    public static let currentSchemaVersion = 2
    /// Bound on how many settings an import may carry, so a hostile file cannot
    /// flood `UserDefaults` or stall the main thread.
    public static let maximumImportedSettings = 5_000

    /// Explicit allowlist of safe, non-executable `purah.*` preference keys
    /// permitted for configuration export (default mode) and import.
    ///
    /// Fail-closed by design: any key absent from this allowlist — including
    /// executable CLI harnesses (`purah.plugin.ai.cliHarnesses`), runnable
    /// scripts (`purah.runway.actions`, `purah.plugin.scripts.actions`),
    /// dynamic plugin loaders (`purah.pendingDynamicPluginLoad`,
    /// `purah.dynamicPluginPackagePaths`, `purah.dynamicPluginPaths`,
    /// `purah.jsPluginPaths`), AI routing endpoints/providers, MCP server
    /// commands, filesystem grants, and credentials — is excluded on export
    /// and rejected on import.
    public static let allowedPreferenceKeys: Set<String> = [
        // Core workspace layout, rail geometry & trigger ergonomics
        "purah.pods",
        "purah.railBarWidth",
        "purah.edgeTriggerMode",
        "purah.edgeTriggerSensitivity",
        "purah.customInitialDwellMs",
        "purah.customExitGraceMs",
        "purah.customCatchCorridorPt",
        "purah.customPushForceThreshold",
        "purah.customPushResistanceBarrier",
        "purah.displayTargetMode",
        "purah.customPodWidths",
        "purah.customPodColors",
        "purah.isDynamicBreathingEnabled",
        "purah.externalDecomposedStates",
        "purah.contextProfiles",
        "purah.isAppProfileSwitchingEnabled",
        // Hotkeys & haptics
        "purah.hotkey.keyCode",
        "purah.hotkey.modifiers",
        "purah.sculptorHotkey.keyCode",
        "purah.sculptorHotkey.modifiers",
        "purah.isTrackpadHapticsEnabled",
        "purah.isControlHapticEnabled",
        "purah.isDrawerPopHapticEnabled",
        // Alerts, quiet hours & sounds
        "purah.alertMasterEnabled",
        "purah.alertStyle",
        "purah.alertStyleOverride",
        "purah.alertChannels",
        "purah.alertDisabledPods",
        "purah.podAlertChannels",
        "purah.podAlertSounds",
        "purah.podAlertStyles",
        "purah.isEventToastAlertEnabled",
        "purah.isToastSoundEnabled",
        "purah.toastNotificationSound",
        "purah.quietHours",
        // App preferences, localization, theme, updater & migration flags
        "purah.appLanguage",
        "purah.launchAtLogin",
        "purah.activeThemePackId",
        "purah.forceMonochromePods",
        "purah.themeStyle",
        "purah.appearanceMode",
        "purah.isTerminalCommandSuggestEnabled",
        "purah.updater.autoCheck",
        "purah.installedPluginIds",
        "purah.hasCompletedOnboarding",
        "purah.didAutoInstallAIPlugin",
        "purah.didRepairLegacyAutoStacks_v1",
        "purah.didRestoreDefaultStacks_v0723",
        "purah.didSeedMajorGroups.left",
        "purah.didSeedMajorGroups.right",
        // Legacy root pod preference keys migrated by PurahWorkspaceStore.loadPersistentState
        "purah.calendarMaxRailEvents",
        "purah.todoMaxRailTasks",
        "purah.clipboardMaxRailItems",
        "purah.vitals.isDecomposed",
        "purah.vitals.enabledMetrics",
        "purah.vitals.thresholds",
        "purah.scripts.isDecomposed",
        "purah.scripts.enabledActionIds",
        "purah.ai.isDecomposed",
        "purah.ai.rolePresets",
        "purah.ai.enabledActions",
        // Built-in plugin non-executable preferences (ScopedPluginStorage)
        // AI (UI/model/tone preferences only — excludes provider/endpoint routing, CLI harnesses, MCP, allowedFilePaths, keys)
        "purah.plugin.ai.isDecomposed",
        "purah.plugin.ai.maxRailRoles",
        "purah.plugin.ai.rolePresets",
        "purah.plugin.ai.enabledActions",
        "purah.plugin.ai.selectedRoleId",
        "purah.plugin.ai.selectedPolishTone",
        "purah.plugin.ai.translateTargetLanguage",
        "purah.plugin.ai.polishTargetLanguage",
        "purah.plugin.ai.retentionPeriod",
        "purah.plugin.ai.openAIModel",
        "purah.plugin.ai.anthropicModel",
        "purah.plugin.ai.ollamaModel",
        "purah.plugin.ai.contextPreferences",
        "purah.plugin.ai.skillConfig",
        "purah.plugin.ai.fetchedModels",
        // Calendar
        "purah.plugin.calendar.scope",
        "purah.plugin.calendar.alertLeadTime",
        "purah.plugin.calendar.isDecomposed",
        "purah.plugin.calendar.overflowStrategy",
        "purah.plugin.calendar.maxRailEvents",
        "purah.plugin.calendar.isEventGlowAlertEnabled",
        // Todo
        "purah.plugin.todo.scope",
        "purah.plugin.todo.maxRailTodos",
        "purah.plugin.todo.todos",
        // Clipboard
        "purah.plugin.clipboard.isDecomposed",
        "purah.plugin.clipboard.maxRailItems",
        "purah.plugin.clipboard.retentionPeriod",
        "purah.plugin.clipboard.diskQuota",
        "purah.plugin.clipboard.autoPruneOnQuota",
        // Music
        "purah.plugin.music.railStyle",
        "purah.plugin.music.dynamicSubStyle",
        "purah.plugin.music.rhythmOffsetMs",
        "purah.plugin.music.isWaveformAnimationEnabled",
        // Notes
        "purah.plugin.notes.availableTags",
        "purah.plugin.notes.isPreviewMode",
        "purah.plugin.notes.retentionPeriod",
        "purah.plugin.notes.diskQuota",
        "purah.plugin.notes.autoPrune",
        "purah.plugin.notes.editorFontFamily",
        "purah.plugin.notes.editorFontSize",
        "purah.plugin.notes.noteContent",
        // Scripts (display/layout preferences only — excludes executable `actions` scripts)
        "purah.plugin.scripts.isDecomposed",
        "purah.plugin.scripts.enabledActionIds",
        "purah.plugin.scripts.maxRailActions",
        // Shelf (retention/behavior only — excludes host-specific file paths)
        "purah.plugin.shelf.retentionPeriod",
        "purah.plugin.shelf.diskQuota",
        "purah.plugin.shelf.autoPrune",
        "purah.plugin.shelf.autoRemoveOnDrag",
        // Terminal
        "purah.plugin.terminal.fontFamily",
        "purah.plugin.terminal.fontSize",
        // Vitals
        "purah.plugin.vitals.isDecomposed",
        "purah.plugin.vitals.enabledMetrics",
        "purah.plugin.vitals.headerMetric",
        "purah.plugin.vitals.processSortMetric",
        "purah.plugin.vitals.maxRailMetrics",
        "purah.plugin.vitals.thresholds",
        "purah.plugin.vitals.batteryChargeAlertConfig",
        "purah.plugin.vitals.pingTarget",
        "purah.plugin.vitals.samplingIntervalSeconds",
        "purah.plugin.vitals.dashboardScopes",
        "purah.plugin.vitals.metricScopes",
    ]

    /// Keys carrying executable scripts, CLI harnesses, or dynamic loader paths
    /// that must never be exported or imported, even when `includeSecrets` or
    /// `allowSecrets` is set.
    private static let executableExclusionFragments = [
        "cliharness",
        "customclipath",
        "customcliarguments",
        "pendingdynamicpluginload",
        "dynamicpluginpackagepaths",
        "dynamicpluginpaths",
        "jspluginpaths",
        "runway.actions",
        "scripts.actions",
        "allowedfilepaths",
    ]

    private static func isExecutableOrLoaderKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        return executableExclusionFragments.contains { lowered.contains($0) }
    }

    /// Returns `true` when `key` is an explicitly allowlisted, safe,
    /// non-executable `purah.*` preference key.
    public static func isAllowedPreferenceKey(_ key: String) -> Bool {
        guard key.hasPrefix("purah."),
              !key.hasSuffix(".transient"),
              !key.hasSuffix(".lock"),
              !key.hasSuffix(".corrupt"),
              !PurahSecretKeys.isSecret(key),
              !isExecutableOrLoaderKey(key) else {
            return false
        }
        return allowedPreferenceKeys.contains(key)
    }

    /// Determines whether `key` may be included in an exported backup.
    /// Safe allowlisted keys are exported by default; secret/MCP keys are only
    /// exported when `includeSecrets == true`; executable/loader/script keys are
    /// never exported.
    public static func isExportableKey(_ key: String, includeSecrets: Bool) -> Bool {
        if isAllowedPreferenceKey(key) {
            return true
        }
        guard includeSecrets,
              key.hasPrefix("purah."),
              !key.hasSuffix(".transient"),
              !key.hasSuffix(".lock"),
              !key.hasSuffix(".corrupt"),
              !isExecutableOrLoaderKey(key) else {
            return false
        }
        let lowered = key.lowercased()
        return PurahSecretKeys.isSecret(key) || lowered.contains("mcpservers")
    }

    /// Determines whether `key` may be applied from an imported backup.
    /// Only explicitly allowlisted safe preference keys are accepted (plus
    /// credential keys only when `allowSecrets == true`). Executable,
    /// routing, MCP, and plugin-loader keys are always rejected.
    public static func isImportableKey(_ key: String, allowSecrets: Bool = false) -> Bool {
        if isAllowedPreferenceKey(key) {
            return true
        }
        guard allowSecrets,
              key.hasPrefix("purah."),
              !key.hasSuffix(".transient"),
              !key.hasSuffix(".lock"),
              !key.hasSuffix(".corrupt"),
              !isExecutableOrLoaderKey(key) else {
            return false
        }
        let lowered = key.lowercased()
        guard !lowered.contains("mcpservers"),
              !lowered.contains("baseurl"),
              !lowered.contains("endpoint"),
              !lowered.contains("selectedprovider") else {
            return false
        }
        return PurahSecretKeys.isSecret(key)
    }

    public static func exportBackupData(
        from store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        includeSecrets: Bool = false,
        themeStore: ThemePackStore? = nil
    ) throws -> Data {
        store.savePersistentState()

        var settings: [String: PurahConfigValue] = [:]
        let dict = defaults.dictionaryRepresentation()

        for (key, rawValue) in dict where Self.isExportableKey(key, includeSecrets: includeSecrets) {
            if let configVal = convertToConfigValue(rawValue) {
                settings[key] = configVal
            }
        }

        let backup = PurahConfigurationBackup(
            schemaVersion: currentSchemaVersion,
            appVersion: PurahCore.version,
            exportedAt: Date(),
            settings: settings,
            importedThemes: themeStore.map { $0.importedPacks.isEmpty ? nil : $0.importedPacks } ?? nil
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(backup)
    }

    public enum ImportError: LocalizedError {
        case unsupportedSchema(Int)
        case tooManySettings(Int)
        case rejectedKeys([String])

        public var errorDescription: String? {
            switch self {
            case .unsupportedSchema(let version):
                return "This backup was written by a newer version of Purah (schema \(version)). Update Purah and try again."
            case .tooManySettings(let count):
                return "This backup contains \(count) settings, which exceeds the supported limit."
            case .rejectedKeys(let keys):
                return "This backup contains unsupported settings: \(keys.prefix(5).joined(separator: ", "))"
            }
        }
    }

    public static func importBackupData(
        _ data: Data,
        into store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        allowSecrets: Bool = false,
        themeStore: ThemePackStore? = nil
    ) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(PurahConfigurationBackup.self, from: data)

        guard backup.schemaVersion <= currentSchemaVersion else {
            throw ImportError.unsupportedSchema(backup.schemaVersion)
        }
        guard backup.settings.count <= maximumImportedSettings else {
            throw ImportError.tooManySettings(backup.settings.count)
        }

        // Fail-closed explicit allowlist: only known, safe, non-executable
        // `purah.*` preference keys may be imported. Executable script/CLI
        // harness/dynamic-plugin-loader/routing keys are unconditionally refused.
        let accepted = backup.settings.keys.filter { key in
            Self.isImportableKey(key, allowSecrets: allowSecrets)
        }
        let rejected = backup.settings.keys.filter { !accepted.contains($0) }

        for key in accepted {
            guard let configValue = backup.settings[key] else { continue }
            switch configValue {
            case .string(let str):
                defaults.set(str, forKey: key)
            case .int(let intVal):
                defaults.set(intVal, forKey: key)
            case .double(let dbl):
                defaults.set(dbl, forKey: key)
            case .bool(let boolVal):
                defaults.set(boolVal, forKey: key)
            case .stringArray(let arr):
                defaults.set(arr, forKey: key)
            case .dataBase64(let base64Str):
                if let rawData = Data(base64Encoded: base64Str) {
                    if let plist = try? PropertyListSerialization.propertyList(from: rawData, options: [], format: nil),
                       plist is [String: Any] || plist is [Any] {
                        defaults.set(plist, forKey: key)
                    } else {
                        defaults.set(rawData, forKey: key)
                    }
                }
            }
        }

        if let themeStore, let importedThemes = backup.importedThemes, !importedThemes.isEmpty {
            var skippedThemeIDs: [String] = []
            for pack in importedThemes where !BuiltInThemePacks.builtInIDs.contains(pack.id) {
                do {
                    let data = try JSONEncoder().encode(pack)
                    _ = try themeStore.importThemePack(from: data)
                } catch {
                    skippedThemeIDs.append(pack.id)
                }
            }
            if !skippedThemeIDs.isEmpty {
                DiagnosticLogger.shared.warn(
                    "Backup",
                    "Skipped invalid theme packs during restore: \(skippedThemeIDs.joined(separator: ", "))"
                )
            }
            themeStore.reloadImportedThemes()
        }

        store.loadPersistentState()

        if let langStr = defaults.string(forKey: "purah.appLanguage") {
            // A backup from an earlier build can carry a language this build
            // no longer offers; resolve it to the system language and write
            // that back instead of leaving an unrepresentable raw value.
            LocalizationManager.shared.currentLanguage =
                AppLanguage(rawValue: langStr) ?? .system
        }

        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()

        if !rejected.isEmpty {
            DiagnosticLogger.shared.warn(
                "Backup",
                "Ignored \(rejected.count) unsupported setting(s) while importing: \(rejected.sorted().prefix(10).joined(separator: ", "))"
            )
        }
    }

    public static func resetToFactoryDefaults(store: PurahWorkspaceStore, defaults: UserDefaults = .standard, triggerOnboarding: Bool = false) {
        let dict = defaults.dictionaryRepresentation()
        for key in dict.keys where key.hasPrefix("purah.") {
            defaults.removeObject(forKey: key)
        }

        defaults.set(true, forKey: "purah.didAutoInstallAIPlugin")
        // The store, not this function, owns "what a fresh install looks like".
        // Setting a few fields by hand here is what made reset leave quiet
        // hours, profiles and the rest in place: `savePersistentState` writes
        // every property, so anything not reset was written straight back.
        store.applyFreshInstallDefaults()

        store.savePersistentState()
        store.onWindowsRebuildNeeded?()

        if triggerOnboarding {
            store.startInteractiveOnboarding(clearAllPods: false)
        }
    }

    private static func convertToConfigValue(_ value: Any) -> PurahConfigValue? {
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            } else if CFNumberIsFloatType(num as CFNumber) {
                return .double(num.doubleValue)
            } else {
                return .int(num.intValue)
            }
        } else if let str = value as? String {
            return .string(str)
        } else if let arr = value as? [String] {
            return .stringArray(arr)
        } else if let data = value as? Data {
            return .dataBase64(data.base64EncodedString())
        } else if let dict = value as? [String: Any] {
            if let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0) {
                return .dataBase64(data.base64EncodedString())
            }
        } else if let arr = value as? [Any] {
            if let data = try? PropertyListSerialization.data(fromPropertyList: arr, format: .binary, options: 0) {
                return .dataBase64(data.base64EncodedString())
            }
        }
        return nil
    }
}
