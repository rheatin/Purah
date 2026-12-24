// Sources/PurahCore/Storage/PurahConfigBackupManager.swift
import Foundation
import CoreGraphics
import CryptoKit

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
    public nonisolated static let currentSchemaVersion = 2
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
        "purah.aiQuickAskHotKeyEnabled",
        "purah.aiQuickAskHotKeyShortcut",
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
        "purah.plugin.ai.personalPlaybooksJSON",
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
        case invalidArchive(String)
        case unsafeArchivePath(String)
        case archiveIntegrityMismatch(String)
        case archiveToolUnavailable(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedSchema(let version):
                return "This backup was written by a newer version of Purah (schema \(version)). Update Purah and try again."
            case .tooManySettings(let count):
                return "This backup contains \(count) settings, which exceeds the supported limit."
            case .rejectedKeys(let keys):
                return "This backup contains unsupported settings: \(keys.prefix(5).joined(separator: ", "))"
            case .invalidArchive(let detail):
                return "This backup archive could not be read: \(detail)"
            case .unsafeArchivePath(let path):
                return "This backup archive was rejected because it contains an unsafe path or symbolic link: \(path)"
            case .archiveIntegrityMismatch(let path):
                return "This backup archive failed integrity verification for \(path)."
            case .archiveToolUnavailable(let tool):
                return "System archive utility (\(tool)) is unavailable."
            }
        }
    }

    public static func importBackupData(
        _ data: Data,
        into store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        allowSecrets: Bool = false,
        themeStore: ThemePackStore? = nil,
        cleanSlate: Bool = false,
        onRestoreCompleted: (@MainActor () -> Void)? = nil
    ) throws {
        _ = try importBackupDataReturningReport(
            data,
            into: store,
            defaults: defaults,
            allowSecrets: allowSecrets,
            themeStore: themeStore,
            cleanSlate: cleanSlate,
            onRestoreCompleted: onRestoreCompleted
        )
    }

    @discardableResult
    private static func importBackupDataReturningReport(
        _ data: Data,
        into store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        allowSecrets: Bool = false,
        themeStore: ThemePackStore? = nil,
        cleanSlate: Bool = false,
        onRestoreCompleted: (@MainActor () -> Void)? = nil
    ) throws -> (restoredCount: Int, prunedCount: Int, rejectedKeys: [String]) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(PurahConfigurationBackup.self, from: data)

        guard backup.schemaVersion <= currentSchemaVersion else {
            throw ImportError.unsupportedSchema(backup.schemaVersion)
        }
        guard backup.settings.count <= maximumImportedSettings else {
            throw ImportError.tooManySettings(backup.settings.count)
        }

        let previousPodStates = Dictionary(uniqueKeysWithValues: store.pods.map { ($0.id, $0.isEnabled) })

        // Fail-closed explicit allowlist: only known, safe, non-executable
        // `purah.*` preference keys may be imported. Executable script/CLI
        // harness/dynamic-plugin-loader/routing keys are unconditionally refused.
        let accepted = backup.settings.keys.filter { key in
            Self.isImportableKey(key, allowSecrets: allowSecrets)
        }
        let acceptedSet = Set(accepted)
        let rejected = backup.settings.keys.filter { !acceptedSet.contains($0) }.sorted()

        var prunedCount = 0
        if cleanSlate {
            // Remove stale allowlisted preference keys that are absent from the
            // incoming backup so old layout/theme/plugin settings do not linger
            // after restore. Non-allowlisted keys (secrets, quarantine blobs,
            // locks) are intentionally left untouched.
            let existingKeys = defaults.dictionaryRepresentation().keys
            for key in existingKeys where Self.isAllowedPreferenceKey(key) && !acceptedSet.contains(key) {
                defaults.removeObject(forKey: key)
                prunedCount += 1
            }
            // Reset in-memory properties to fresh-install defaults before
            // loading the restored keys so omitted keys revert cleanly too.
            store.applyFreshInstallDefaults()
        }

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

        // Notify pod lifecycle observers for every pod whose enabled state
        // changed during restore so services/plugins start or stop cleanly.
        for pod in store.pods {
            if previousPodStates[pod.id] != pod.isEnabled {
                store.onPodEnabledChanged?(pod.id, pod.isEnabled)
            }
        }

        store.invalidateLayoutCache()
        store.onWindowsRebuildNeeded?()
        onRestoreCompleted?()

        if !rejected.isEmpty {
            DiagnosticLogger.shared.warn(
                "Backup",
                "Ignored \(rejected.count) unsupported setting(s) while importing: \(rejected.prefix(10).joined(separator: ", "))"
            )
        }

        return (accepted.count, prunedCount, rejected)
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

// MARK: - Portable `.purahbackup` Complete Local Archive

/// File-backed user content domains under `Application Support/Purah/` that can
/// be bundled into a portable `.purahbackup` archive.
public enum PurahBackupContentDomain: String, Codable, CaseIterable, Sendable, Hashable {
    /// Quick Notes data and assets (`Plugins/notes/data/`, `Plugins/notes/assets/`).
    case notes
    /// Drop Shelf metadata index (`Plugins/shelf/data/index.json`) — metadata only.
    case shelfMetadata
    /// Clipboard starred/pinned favorites (`Clipboard/metadata/index.json` filtered
    /// to `isFavorite == true`) plus their referenced text/image assets.
    case clipboardFavorites
    /// Non-executable Scripts Runway catalog metadata (titles, icons, command
    /// types, timeouts — excluding executable `scriptContent` bodies).
    case scriptsMetadata
}

/// Safe, non-executable snapshot of a Script Runway action's catalog metadata.
public struct PurahScriptActionMetadata: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let systemIcon: String
    public let commandType: ScriptCommandType
    public let description: String
    public let showNotification: Bool
    public let timeoutSeconds: Int?

    public init(from action: ScriptActionItem) {
        self.id = action.id
        self.name = action.name
        self.systemIcon = action.systemIcon
        self.commandType = action.commandType
        self.description = action.description
        self.showNotification = action.showNotification
        self.timeoutSeconds = action.timeoutSeconds
    }
}

/// Options controlling portable `.purahbackup` export and restore behavior.
public struct PurahBackupArchiveOptions: Sendable, Equatable {
    /// Export: include secret preference keys when true.
    /// Import: allow importing secret preference keys when true.
    public var includeSecrets: Bool
    /// File-backed user content domains to include in export / restore.
    public var contentDomains: Set<PurahBackupContentDomain>
    /// Explicit opt-in gate for executable Script Runway action bodies.
    /// Defaults to `false` on both export and import so untrusted archives
    /// never inject runnable shell/AppleScript code automatically.
    public var includeExecutableScripts: Bool
    /// When `true` (default for `.purahbackup`), stale allowlisted `purah.*`
    /// preference keys absent from the archive are pruned before restoring.
    public var cleanSlateRestore: Bool

    public init(
        includeSecrets: Bool = false,
        contentDomains: Set<PurahBackupContentDomain> = Set(PurahBackupContentDomain.allCases),
        includeExecutableScripts: Bool = false,
        cleanSlateRestore: Bool = true
    ) {
        self.includeSecrets = includeSecrets
        self.contentDomains = contentDomains
        self.includeExecutableScripts = includeExecutableScripts
        self.cleanSlateRestore = cleanSlateRestore
    }
}

public struct PurahBackupArchiveEntry: Codable, Equatable, Sendable {
    public let relativePath: String
    public let domain: String
    public let sizeBytes: Int64
    public let sha256: String

    public init(relativePath: String, domain: String, sizeBytes: Int64, sha256: String) {
        self.relativePath = relativePath
        self.domain = domain
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

public struct PurahBackupArchiveManifest: Codable, Equatable, Sendable {
    public static let currentArchiveVersion = 1

    public let archiveVersion: Int
    public let schemaVersion: Int
    public let appVersion: String
    public let exportedAt: Date
    public let includedDomains: [PurahBackupContentDomain]
    public let containsExecutableScripts: Bool
    public let entries: [PurahBackupArchiveEntry]

    public init(
        archiveVersion: Int = Self.currentArchiveVersion,
        schemaVersion: Int = PurahConfigBackupManager.currentSchemaVersion,
        appVersion: String = PurahCore.version,
        exportedAt: Date = Date(),
        includedDomains: [PurahBackupContentDomain],
        containsExecutableScripts: Bool = false,
        entries: [PurahBackupArchiveEntry]
    ) {
        self.archiveVersion = archiveVersion
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.includedDomains = includedDomains
        self.containsExecutableScripts = containsExecutableScripts
        self.entries = entries
    }
}

public struct PurahBackupRestoreResult: Equatable, Sendable {
    public let restoredSettingCount: Int
    public let prunedSettingCount: Int
    public let rejectedKeys: [String]
    public let restoredDomains: Set<PurahBackupContentDomain>
    public let restoredFileCount: Int
    public let restoredExecutableScripts: Bool

    public init(
        restoredSettingCount: Int,
        prunedSettingCount: Int,
        rejectedKeys: [String],
        restoredDomains: Set<PurahBackupContentDomain>,
        restoredFileCount: Int,
        restoredExecutableScripts: Bool
    ) {
        self.restoredSettingCount = restoredSettingCount
        self.prunedSettingCount = prunedSettingCount
        self.rejectedKeys = rejectedKeys
        self.restoredDomains = restoredDomains
        self.restoredFileCount = restoredFileCount
        self.restoredExecutableScripts = restoredExecutableScripts
    }
}

public extension PurahConfigBackupManager {
    static let archiveFileExtension = "purahbackup"
    static let maximumArchiveEntries = 10_000
    static let maximumArchiveUncompressedBytes: Int64 = 512 * 1024 * 1024

    private static let archiveManifestFilename = "manifest.json"
    private static let archiveConfigFilename = "config.json"
    private static let archiveScriptsMetadataPath = "content/scripts/metadata.json"
    private static let archiveScriptsExecutablePath = "content/scripts/executable-actions.json"
    private static let archiveShelfIndexPath = "content/shelf/data/index.json"
    private static let archiveClipboardFavoritesPath = "content/clipboard/favorites.json"

    static var defaultAppSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Purah", isDirectory: true)
    }

    /// Returns `true` when `data` begins with a ZIP local-file or empty-archive header (`PK\x03\x04` / `PK\x05\x06`).
    static func isPortableArchiveData(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]
        let b3 = data[data.startIndex + 3]
        return b0 == 0x50 && b1 == 0x4B && ((b2 == 0x03 && b3 == 0x04) || (b2 == 0x05 && b3 == 0x06))
    }

    /// Strictly validates an archive-internal relative path, blocking absolute
    /// paths, `..` / `.` traversal components, Windows backslashes, and NUL bytes.
    static func validateArchiveRelativePath(_ rawPath: String) throws {
        let trimmed = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.contains(":") else {
            throw ImportError.unsafeArchivePath(rawPath)
        }
        let components = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        for component in components {
            if component.isEmpty || component == "." || component == ".." {
                throw ImportError.unsafeArchivePath(rawPath)
            }
        }
    }

    /// Exports a portable `.purahbackup` ZIP archive containing `config.json`,
    /// `manifest.json` (with per-file SHA-256 checksums), and selected file-backed
    /// user content under `Application Support/Purah/`.
    @discardableResult
    static func exportPortableArchive(
        to destinationURL: URL,
        from store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        appSupportDirectory: URL? = nil,
        themeStore: ThemePackStore? = nil,
        options: PurahBackupArchiveOptions = PurahBackupArchiveOptions()
    ) throws -> PurahBackupArchiveManifest {
        let fm = FileManager.default
        let supportRoot = appSupportDirectory ?? Self.defaultAppSupportDirectory
        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("purah-backup-export-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        var entries: [PurahBackupArchiveEntry] = []

        // 1. Export allowlisted preferences JSON (`config.json`)
        let configData = try exportBackupData(
            from: store,
            defaults: defaults,
            includeSecrets: options.includeSecrets,
            themeStore: themeStore
        )
        try writeStagedFile(
            data: configData,
            relativePath: archiveConfigFilename,
            domain: "config",
            in: stagingDir,
            entries: &entries
        )

        var includedDomains: Set<PurahBackupContentDomain> = []

        // 2. Notes (`Plugins/notes/data/` and `Plugins/notes/assets/`)
        if options.contentDomains.contains(.notes) {
            let notesRoot = supportRoot
                .appendingPathComponent("Plugins", isDirectory: true)
                .appendingPathComponent("notes", isDirectory: true)
            var exportedAny = false
            for bucket in ["data", "assets"] {
                let sourceBucket = notesRoot.appendingPathComponent(bucket, isDirectory: true)
                let copied = try copyRegularTreeToStaging(
                    from: sourceBucket,
                    relativePrefix: "content/notes/\(bucket)",
                    domain: PurahBackupContentDomain.notes.rawValue,
                    stagingDir: stagingDir,
                    entries: &entries,
                    skipCorruptFiles: true
                )
                if copied > 0 { exportedAny = true }
            }
            if exportedAny { includedDomains.insert(.notes) }
        }

        // 3. Drop Shelf metadata (`Plugins/shelf/data/index.json`)
        if options.contentDomains.contains(.shelfMetadata) {
            let shelfIndex = supportRoot
                .appendingPathComponent("Plugins", isDirectory: true)
                .appendingPathComponent("shelf", isDirectory: true)
                .appendingPathComponent("data", isDirectory: true)
                .appendingPathComponent("index.json")
            if isSafeRegularFile(at: shelfIndex), let indexData = try? Data(contentsOf: shelfIndex) {
                try writeStagedFile(
                    data: indexData,
                    relativePath: archiveShelfIndexPath,
                    domain: PurahBackupContentDomain.shelfMetadata.rawValue,
                    in: stagingDir,
                    entries: &entries
                )
                includedDomains.insert(.shelfMetadata)
            }
        }

        // 4. Clipboard favorites/pinned items + referenced assets
        if options.contentDomains.contains(.clipboardFavorites) {
            let clipboardRoot = supportRoot.appendingPathComponent("Clipboard", isDirectory: true)
            let clipboardIndex = clipboardRoot
                .appendingPathComponent("metadata", isDirectory: true)
                .appendingPathComponent("index.json")
            if isSafeRegularFile(at: clipboardIndex),
               let raw = try? Data(contentsOf: clipboardIndex),
               let items = try? JSONDecoder().decode([ClipboardItem].self, from: raw) {
                let favorites = items.filter(\.isFavorite)
                if !favorites.isEmpty {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let favData = try encoder.encode(favorites)
                    try writeStagedFile(
                        data: favData,
                        relativePath: archiveClipboardFavoritesPath,
                        domain: PurahBackupContentDomain.clipboardFavorites.rawValue,
                        in: stagingDir,
                        entries: &entries
                    )

                    var copiedPaths: Set<String> = []
                    for item in favorites {
                        if let textAsset = item.textAssetFileName,
                           isSafeFilename(textAsset) {
                            let src = clipboardRoot
                                .appendingPathComponent("assets", isDirectory: true)
                                .appendingPathComponent(textAsset)
                            let rel = "content/clipboard/assets/\(textAsset)"
                            if copiedPaths.insert(rel).inserted,
                               isSafeRegularFile(at: src),
                               let assetData = try? Data(contentsOf: src) {
                                try writeStagedFile(
                                    data: assetData,
                                    relativePath: rel,
                                    domain: PurahBackupContentDomain.clipboardFavorites.rawValue,
                                    in: stagingDir,
                                    entries: &entries
                                )
                            }
                        }
                        if case .image(let filePath, let thumbnailPath, _, _, _) = item.type {
                            let imgName = URL(fileURLWithPath: filePath).lastPathComponent
                            if isSafeFilename(imgName) {
                                let src = clipboardRoot
                                    .appendingPathComponent("images", isDirectory: true)
                                    .appendingPathComponent(imgName)
                                let rel = "content/clipboard/images/\(imgName)"
                                if copiedPaths.insert(rel).inserted,
                                   isSafeRegularFile(at: src),
                                   let imgData = try? Data(contentsOf: src) {
                                    try writeStagedFile(
                                        data: imgData,
                                        relativePath: rel,
                                        domain: PurahBackupContentDomain.clipboardFavorites.rawValue,
                                        in: stagingDir,
                                        entries: &entries
                                    )
                                }
                            }
                            let thumbName = URL(fileURLWithPath: thumbnailPath).lastPathComponent
                            if isSafeFilename(thumbName) {
                                let src = clipboardRoot
                                    .appendingPathComponent("thumbnails", isDirectory: true)
                                    .appendingPathComponent(thumbName)
                                let rel = "content/clipboard/thumbnails/\(thumbName)"
                                if copiedPaths.insert(rel).inserted,
                                   isSafeRegularFile(at: src),
                                   let thumbData = try? Data(contentsOf: src) {
                                    try writeStagedFile(
                                        data: thumbData,
                                        relativePath: rel,
                                        domain: PurahBackupContentDomain.clipboardFavorites.rawValue,
                                        in: stagingDir,
                                        entries: &entries
                                    )
                                }
                            }
                        }
                    }
                    includedDomains.insert(.clipboardFavorites)
                }
            }
        }

        // 5. Scripts metadata (non-executable by default; executable bodies strictly opt-in)
        var containsExecutableScripts = false
        if let actionsData = defaults.data(forKey: ScriptRunwayService.actionsDefaultsKey),
           let actions = try? JSONDecoder().decode([ScriptActionItem].self, from: actionsData),
           !actions.isEmpty {
            if options.contentDomains.contains(.scriptsMetadata) {
                let metadata = actions.map(PurahScriptActionMetadata.init(from:))
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let metaData = try encoder.encode(metadata)
                try writeStagedFile(
                    data: metaData,
                    relativePath: archiveScriptsMetadataPath,
                    domain: PurahBackupContentDomain.scriptsMetadata.rawValue,
                    in: stagingDir,
                    entries: &entries
                )
                includedDomains.insert(.scriptsMetadata)
            }
            if options.includeExecutableScripts {
                try writeStagedFile(
                    data: actionsData,
                    relativePath: archiveScriptsExecutablePath,
                    domain: "scriptsExecutable",
                    in: stagingDir,
                    entries: &entries
                )
                containsExecutableScripts = true
            }
        }

        let manifest = PurahBackupArchiveManifest(
            archiveVersion: PurahBackupArchiveManifest.currentArchiveVersion,
            schemaVersion: currentSchemaVersion,
            appVersion: PurahCore.version,
            exportedAt: Date(),
            includedDomains: includedDomains.sorted { $0.rawValue < $1.rawValue },
            containsExecutableScripts: containsExecutableScripts,
            entries: entries.sorted { $0.relativePath < $1.relativePath }
        )

        let manifestEncoder = JSONEncoder()
        manifestEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        manifestEncoder.dateEncodingStrategy = .iso8601
        let manifestData = try manifestEncoder.encode(manifest)
        try manifestData.write(
            to: stagingDir.appendingPathComponent(archiveManifestFilename),
            options: .atomic
        )

        // Package staged directory into a temporary ZIP, then move atomically under NSFileCoordinator
        let tempArchiveURL = fm.temporaryDirectory
            .appendingPathComponent("purah-backup-\(UUID().uuidString).\(archiveFileExtension)")
        defer { try? fm.removeItem(at: tempArchiveURL) }

        try runZip(stagingDir: stagingDir, outputArchiveURL: tempArchiveURL)

        try coordinateWrite(to: destinationURL) { coordinatedURL in
            let parent = coordinatedURL.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: coordinatedURL.path) {
                try fm.removeItem(at: coordinatedURL)
            }
            try fm.copyItem(at: tempArchiveURL, to: coordinatedURL)
        }

        return manifest
    }

    /// Imports a portable `.purahbackup` ZIP archive with pre- and post-extraction
    /// path-traversal/symlink checks, SHA-256 entry integrity verification,
    /// fail-closed preference allowlist + clean-slate restore, and restore hooks.
    @discardableResult
    static func importPortableArchive(
        from sourceURL: URL,
        into store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        appSupportDirectory: URL? = nil,
        themeStore: ThemePackStore? = nil,
        options: PurahBackupArchiveOptions = PurahBackupArchiveOptions(),
        onRestoreCompleted: (@MainActor () -> Void)? = nil
    ) throws -> PurahBackupRestoreResult {
        let fm = FileManager.default
        let supportRoot = appSupportDirectory ?? Self.defaultAppSupportDirectory

        // Read coordinated copy into isolated temp file so external writers cannot mutate mid-extract
        let tempCopyURL = fm.temporaryDirectory
            .appendingPathComponent("purah-backup-import-\(UUID().uuidString).\(archiveFileExtension)")
        defer { try? fm.removeItem(at: tempCopyURL) }

        try coordinateRead(from: sourceURL) { coordinatedURL in
            try fm.copyItem(at: coordinatedURL, to: tempCopyURL)
        }

        let headerData = try Data(contentsOf: tempCopyURL, options: [.mappedIfSafe])
        guard isPortableArchiveData(headerData) else {
            throw ImportError.invalidArchive("File is not a valid .purahbackup ZIP archive.")
        }

        // Pre-extraction inspection: reject path traversal, symlinks, and zip bombs BEFORE writing any bytes
        try inspectZipBeforeExtraction(archiveURL: tempCopyURL)

        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("purah-backup-stage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try runUnzip(archiveURL: tempCopyURL, destinationDir: stagingDir)

        // Post-extraction filesystem audit: reject any symbolic links or escaping canonical paths
        try auditExtractedDirectory(root: stagingDir)

        // Decode and validate manifest
        let manifestURL = stagingDir.appendingPathComponent(archiveManifestFilename)
        guard fm.fileExists(atPath: manifestURL.path),
              let manifestData = try? Data(contentsOf: manifestURL) else {
            throw ImportError.invalidArchive("Missing \(archiveManifestFilename).")
        }
        let manifestDecoder = JSONDecoder()
        manifestDecoder.dateDecodingStrategy = .iso8601
        let manifest: PurahBackupArchiveManifest
        do {
            manifest = try manifestDecoder.decode(PurahBackupArchiveManifest.self, from: manifestData)
        } catch {
            throw ImportError.invalidArchive("Could not decode \(archiveManifestFilename): \(error.localizedDescription)")
        }
        guard manifest.archiveVersion <= PurahBackupArchiveManifest.currentArchiveVersion else {
            throw ImportError.unsupportedSchema(manifest.archiveVersion)
        }
        guard manifest.schemaVersion <= currentSchemaVersion else {
            throw ImportError.unsupportedSchema(manifest.schemaVersion)
        }

        // Verify every manifest entry path and SHA-256 digest before applying anything
        let canonicalStaging = stagingDir.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalStagingPrefix = canonicalStaging.path.hasSuffix("/") ? canonicalStaging.path : canonicalStaging.path + "/"
        for entry in manifest.entries {
            try validateArchiveRelativePath(entry.relativePath)
            let stagedURL = stagingDir.appendingPathComponent(entry.relativePath)
            let resolvedURL = stagedURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolvedURL.path.hasPrefix(canonicalStagingPrefix),
                  isSafeRegularFile(at: stagedURL) else {
                throw ImportError.unsafeArchivePath(entry.relativePath)
            }
            let fileData = try Data(contentsOf: stagedURL)
            let actualHash = sha256Hex(of: fileData)
            guard actualHash == entry.sha256.lowercased() else {
                throw ImportError.archiveIntegrityMismatch(entry.relativePath)
            }
        }

        // Apply preferences from `config.json` through the strict Phase 4.1 allowlist
        let configURL = stagingDir.appendingPathComponent(archiveConfigFilename)
        guard isSafeRegularFile(at: configURL) else {
            throw ImportError.invalidArchive("Missing \(archiveConfigFilename).")
        }
        let configData = try Data(contentsOf: configURL)

        var restoredDomains: Set<PurahBackupContentDomain> = []
        var restoredFileCount = 0
        var restoredExecutableScripts = false

        // Restore file-backed content domains into `supportRoot` before firing completion hook
        if options.contentDomains.contains(.notes) {
            var notesFiles = 0
            for bucket in ["data", "assets"] {
                let stagedBucket = stagingDir
                    .appendingPathComponent("content/notes/\(bucket)", isDirectory: true)
                guard fm.fileExists(atPath: stagedBucket.path) else { continue }
                let destBucket = supportRoot
                    .appendingPathComponent("Plugins", isDirectory: true)
                    .appendingPathComponent("notes", isDirectory: true)
                    .appendingPathComponent(bucket, isDirectory: true)
                if options.cleanSlateRestore, fm.fileExists(atPath: destBucket.path) {
                    try removeDirectoryContents(at: destBucket)
                }
                notesFiles += try restoreRegularTree(from: stagedBucket, to: destBucket)
            }
            if notesFiles > 0 {
                restoredDomains.insert(.notes)
                restoredFileCount += notesFiles
            }
        }

        if options.contentDomains.contains(.shelfMetadata) {
            let stagedShelfIndex = stagingDir.appendingPathComponent(archiveShelfIndexPath)
            if isSafeRegularFile(at: stagedShelfIndex) {
                let destDir = supportRoot
                    .appendingPathComponent("Plugins", isDirectory: true)
                    .appendingPathComponent("shelf", isDirectory: true)
                    .appendingPathComponent("data", isDirectory: true)
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                let destIndex = destDir.appendingPathComponent("index.json")
                let data = try Data(contentsOf: stagedShelfIndex)
                try data.write(to: destIndex, options: .atomic)
                restoredDomains.insert(.shelfMetadata)
                restoredFileCount += 1
            }
        }

        if options.contentDomains.contains(.clipboardFavorites) {
            let stagedFavorites = stagingDir.appendingPathComponent(archiveClipboardFavoritesPath)
            if isSafeRegularFile(at: stagedFavorites) {
                let favData = try Data(contentsOf: stagedFavorites)
                let favorites = try JSONDecoder().decode([ClipboardItem].self, from: favData)
                let clipboardRoot = supportRoot.appendingPathComponent("Clipboard", isDirectory: true)
                let metadataDir = clipboardRoot.appendingPathComponent("metadata", isDirectory: true)
                let imagesDir = clipboardRoot.appendingPathComponent("images", isDirectory: true)
                let thumbnailsDir = clipboardRoot.appendingPathComponent("thumbnails", isDirectory: true)
                let assetsDir = clipboardRoot.appendingPathComponent("assets", isDirectory: true)
                try fm.createDirectory(at: metadataDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: thumbnailsDir, withIntermediateDirectories: true)
                try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

                // Copy referenced assets first
                for (sub, dest) in [("assets", assetsDir), ("images", imagesDir), ("thumbnails", thumbnailsDir)] {
                    let stagedSub = stagingDir.appendingPathComponent("content/clipboard/\(sub)", isDirectory: true)
                    if fm.fileExists(atPath: stagedSub.path) {
                        restoredFileCount += try restoreRegularTree(from: stagedSub, to: dest)
                    }
                }

                // Re-anchor image paths to the destination clipboard directory
                let reanchoredFavorites: [ClipboardItem] = favorites.map { item in
                    guard case .image(let filePath, let thumbnailPath, let w, let h, let bytes) = item.type else {
                        return item
                    }
                    let imgName = URL(fileURLWithPath: filePath).lastPathComponent
                    let thumbName = URL(fileURLWithPath: thumbnailPath).lastPathComponent
                    let newImgPath = isSafeFilename(imgName)
                        ? imagesDir.appendingPathComponent(imgName).path
                        : filePath
                    let newThumbPath = isSafeFilename(thumbName)
                        ? thumbnailsDir.appendingPathComponent(thumbName).path
                        : thumbnailPath
                    return ClipboardItem(
                        id: item.id,
                        type: .image(
                            filePath: newImgPath,
                            thumbnailPath: newThumbPath,
                            pixelWidth: w,
                            pixelHeight: h,
                            byteSize: bytes
                        ),
                        timestamp: item.timestamp,
                        isFavorite: true,
                        textAssetFileName: item.textAssetFileName,
                        fullTextByteCount: item.fullTextByteCount,
                        fullTextSHA256: item.fullTextSHA256
                    )
                }

                let destIndex = metadataDir.appendingPathComponent("index.json")
                let finalItems: [ClipboardItem]
                if options.cleanSlateRestore {
                    finalItems = reanchoredFavorites
                } else if let existingRaw = try? Data(contentsOf: destIndex),
                          let existing = try? JSONDecoder().decode([ClipboardItem].self, from: existingRaw) {
                    let existingIds = Set(reanchoredFavorites.map(\.id))
                    finalItems = reanchoredFavorites + existing.filter { !existingIds.contains($0.id) }
                } else {
                    finalItems = reanchoredFavorites
                }
                let encoded = try JSONEncoder().encode(finalItems)
                try encoded.write(to: destIndex, options: .atomic)
                restoredDomains.insert(.clipboardFavorites)
                restoredFileCount += 1
            }
        }

        if options.contentDomains.contains(.scriptsMetadata) {
            let stagedMeta = stagingDir.appendingPathComponent(archiveScriptsMetadataPath)
            if isSafeRegularFile(at: stagedMeta) {
                let data = try Data(contentsOf: stagedMeta)
                // Validate decodability as non-executable metadata before writing
                _ = try JSONDecoder().decode([PurahScriptActionMetadata].self, from: data)
                let destDir = supportRoot
                    .appendingPathComponent("Plugins", isDirectory: true)
                    .appendingPathComponent("scripts", isDirectory: true)
                    .appendingPathComponent("data", isDirectory: true)
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                try data.write(to: destDir.appendingPathComponent("metadata-backup.json"), options: .atomic)
                restoredDomains.insert(.scriptsMetadata)
                restoredFileCount += 1
            }
        }

        // Executable script import is strictly opt-in and never applied unless
        // `options.includeExecutableScripts == true`.
        if options.includeExecutableScripts {
            let stagedExec = stagingDir.appendingPathComponent(archiveScriptsExecutablePath)
            if isSafeRegularFile(at: stagedExec) {
                let raw = try Data(contentsOf: stagedExec)
                _ = try JSONDecoder().decode([ScriptActionItem].self, from: raw)
                defaults.set(raw, forKey: ScriptRunwayService.actionsDefaultsKey)
                restoredExecutableScripts = true
            }
        }

        let report = try importBackupDataReturningReport(
            configData,
            into: store,
            defaults: defaults,
            allowSecrets: options.includeSecrets,
            themeStore: themeStore,
            cleanSlate: options.cleanSlateRestore,
            onRestoreCompleted: onRestoreCompleted
        )

        return PurahBackupRestoreResult(
            restoredSettingCount: report.restoredCount,
            prunedSettingCount: report.prunedCount,
            rejectedKeys: report.rejectedKeys,
            restoredDomains: restoredDomains,
            restoredFileCount: restoredFileCount,
            restoredExecutableScripts: restoredExecutableScripts
        )
    }

    /// Unified entry point accepting either a `.purahbackup` archive or a legacy `.json` backup file.
    @discardableResult
    static func importBackupFile(
        from sourceURL: URL,
        into store: PurahWorkspaceStore,
        defaults: UserDefaults = .standard,
        appSupportDirectory: URL? = nil,
        themeStore: ThemePackStore? = nil,
        options: PurahBackupArchiveOptions = PurahBackupArchiveOptions(),
        onRestoreCompleted: (@MainActor () -> Void)? = nil
    ) throws -> PurahBackupRestoreResult {
        let peekData = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        if isPortableArchiveData(peekData) || sourceURL.pathExtension.lowercased() == archiveFileExtension {
            return try importPortableArchive(
                from: sourceURL,
                into: store,
                defaults: defaults,
                appSupportDirectory: appSupportDirectory,
                themeStore: themeStore,
                options: options,
                onRestoreCompleted: onRestoreCompleted
            )
        }
        let report = try importBackupDataReturningReport(
            peekData,
            into: store,
            defaults: defaults,
            allowSecrets: options.includeSecrets,
            themeStore: themeStore,
            cleanSlate: options.cleanSlateRestore,
            onRestoreCompleted: onRestoreCompleted
        )
        return PurahBackupRestoreResult(
            restoredSettingCount: report.restoredCount,
            prunedSettingCount: report.prunedCount,
            rejectedKeys: report.rejectedKeys,
            restoredDomains: [],
            restoredFileCount: 0,
            restoredExecutableScripts: false
        )
    }

    // MARK: - Archive Helpers

    private static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isSafeFilename(_ name: String) -> Bool {
        !name.isEmpty &&
        !name.contains("/") &&
        !name.contains("\\") &&
        !name.contains("..") &&
        !name.contains("\0") &&
        name != "." &&
        !name.hasPrefix(".")
    }

    private static func isSafeRegularFile(at url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return false }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeRegular
    }

    private static func writeStagedFile(
        data: Data,
        relativePath: String,
        domain: String,
        in stagingDir: URL,
        entries: inout [PurahBackupArchiveEntry]
    ) throws {
        try validateArchiveRelativePath(relativePath)
        let target = stagingDir.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: target, options: .atomic)
        entries.append(
            PurahBackupArchiveEntry(
                relativePath: relativePath,
                domain: domain,
                sizeBytes: Int64(data.count),
                sha256: sha256Hex(of: data)
            )
        )
    }

    private static func copyRegularTreeToStaging(
        from sourceDir: URL,
        relativePrefix: String,
        domain: String,
        stagingDir: URL,
        entries: inout [PurahBackupArchiveEntry],
        skipCorruptFiles: Bool
    ) throws -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceDir.path, isDirectory: &isDir), isDir.boolValue else {
            return 0
        }
        let canonicalSource = sourceDir.standardizedFileURL.resolvingSymlinksInPath()
        let sourcePrefix = canonicalSource.path.hasSuffix("/") ? canonicalSource.path : canonicalSource.path + "/"

        guard let enumerator = fm.enumerator(
            at: sourceDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var count = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                continue
            }
            guard values.isRegularFile == true else { continue }
            if skipCorruptFiles && fileURL.lastPathComponent.contains(".corrupt") {
                continue
            }
            let resolved = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(sourcePrefix) else { continue }
            let subRelative = String(resolved.path.dropFirst(sourcePrefix.count))
            let archiveRelative = "\(relativePrefix)/\(subRelative)"
            try validateArchiveRelativePath(archiveRelative)
            let data = try Data(contentsOf: fileURL)
            try writeStagedFile(
                data: data,
                relativePath: archiveRelative,
                domain: domain,
                in: stagingDir,
                entries: &entries
            )
            count += 1
        }
        return count
    }

    private static func restoreRegularTree(from stagedDir: URL, to destinationDir: URL) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let canonicalSource = stagedDir.standardizedFileURL.resolvingSymlinksInPath()
        let sourcePrefix = canonicalSource.path.hasSuffix("/") ? canonicalSource.path : canonicalSource.path + "/"
        let canonicalDest = destinationDir.standardizedFileURL.resolvingSymlinksInPath()
        let destPrefix = canonicalDest.path.hasSuffix("/") ? canonicalDest.path : canonicalDest.path + "/"

        guard let enumerator = fm.enumerator(
            at: stagedDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ) else {
            return 0
        }

        var restored = 0
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                throw ImportError.unsafeArchivePath(fileURL.lastPathComponent)
            }
            guard values.isRegularFile == true else { continue }
            let resolvedSrc = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolvedSrc.path.hasPrefix(sourcePrefix) else {
                throw ImportError.unsafeArchivePath(fileURL.path)
            }
            let relPath = String(resolvedSrc.path.dropFirst(sourcePrefix.count))
            try validateArchiveRelativePath(relPath)

            let targetURL = destinationDir.appendingPathComponent(relPath)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let resolvedDest = targetURL.standardizedFileURL.resolvingSymlinksInPath()
            guard resolvedDest.path.hasPrefix(destPrefix) else {
                throw ImportError.unsafeArchivePath(relPath)
            }
            let data = try Data(contentsOf: fileURL)
            try data.write(to: targetURL, options: .atomic)
            restored += 1
        }
        return restored
    }

    private static func removeDirectoryContents(at directory: URL) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for item in items {
            try fm.removeItem(at: item)
        }
    }

    private static func coordinateRead(from url: URL, accessor: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var bodyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
            do {
                try accessor(coordinatedURL)
            } catch {
                bodyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let bodyError { throw bodyError }
    }

    private static func coordinateWrite(to url: URL, accessor: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var bodyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                try accessor(coordinatedURL)
            } catch {
                bodyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let bodyError { throw bodyError }
    }

    private static func runProcess(executable: String, arguments: [String], workingDirectory: URL? = nil) throws -> (status: Int32, stdout: String, stderr: String) {
        guard let resolvedExecutable = ProcessLaunchSanitizer.executablePath(executable),
              FileManager.default.isExecutableFile(atPath: resolvedExecutable) else {
            throw ImportError.archiveToolUnavailable(executable)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolvedExecutable)
        process.arguments = ProcessLaunchSanitizer.argumentList(arguments)
        if let workingDirectory {
            process.currentDirectoryURL = workingDirectory
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }

    private static func runZip(stagingDir: URL, outputArchiveURL: URL) throws {
        let topLevelItems = try FileManager.default
            .contentsOfDirectory(atPath: stagingDir.path)
            .sorted()
        guard !topLevelItems.isEmpty else {
            throw ImportError.invalidArchive("Nothing to archive.")
        }
        let result = try runProcess(
            executable: "/usr/bin/zip",
            arguments: ["-q", "-r", "-X", outputArchiveURL.path] + topLevelItems,
            workingDirectory: stagingDir
        )
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ImportError.invalidArchive(detail.isEmpty ? "zip exited with status \(result.status)" : detail)
        }
    }

    /// Inspects the ZIP central directory using `/usr/bin/unzip -Z` BEFORE any
    /// extraction happens, rejecting traversal paths, symlinks, and zip bombs.
    private static func inspectZipBeforeExtraction(archiveURL: URL) throws {
        let namesResult = try runProcess(
            executable: "/usr/bin/unzip",
            arguments: ["-Z1", archiveURL.path]
        )
        guard namesResult.status == 0 else {
            let detail = namesResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ImportError.invalidArchive(detail.isEmpty ? "Could not inspect archive entries." : detail)
        }

        let entryNames = namesResult.stdout
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty }
        guard !entryNames.isEmpty else {
            throw ImportError.invalidArchive("Archive is empty.")
        }
        guard entryNames.count <= maximumArchiveEntries else {
            throw ImportError.invalidArchive("Archive contains too many entries (\(entryNames.count)).")
        }
        for name in entryNames {
            try validateArchiveRelativePath(name)
        }

        // Check modes and uncompressed sizes via `unzip -Z`
        let detailResult = try runProcess(
            executable: "/usr/bin/unzip",
            arguments: ["-Z", archiveURL.path]
        )
        guard detailResult.status == 0 else {
            throw ImportError.invalidArchive("Could not inspect archive metadata.")
        }

        var totalUncompressedBytes: Int64 = 0
        for line in detailResult.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            // Skip zipinfo header/footer summary lines
            if trimmed.hasPrefix("Archive:") || trimmed.hasPrefix("Zip file size:") || trimmed.contains("files,") {
                continue
            }
            let fields = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let modeField = fields.first else { continue }
            // POSIX symlink mode begins with 'l' (e.g. "lrwxr-xr-x")
            if modeField.hasPrefix("l") {
                let pathHint = fields.last.map(String.init) ?? trimmed
                throw ImportError.unsafeArchivePath(pathHint)
            }
            if fields.count >= 4, let uncompressed = Int64(fields[3]), uncompressed > 0 {
                totalUncompressedBytes += uncompressed
                if totalUncompressedBytes > maximumArchiveUncompressedBytes {
                    throw ImportError.invalidArchive("Archive exceeds the maximum permitted uncompressed size.")
                }
            }
        }
    }

    private static func runUnzip(archiveURL: URL, destinationDir: URL) throws {
        let result = try runProcess(
            executable: "/usr/bin/unzip",
            arguments: ["-qq", "-o", archiveURL.path, "-d", destinationDir.path]
        )
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw ImportError.invalidArchive(detail.isEmpty ? "unzip exited with status \(result.status)" : detail)
        }
    }

    private static func auditExtractedDirectory(root: URL) throws {
        let fm = FileManager.default
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]
        ) else {
            return
        }

        for case let itemURL as URL in enumerator {
            let attrs = try fm.attributesOfItem(atPath: itemURL.path)
            if let fileType = attrs[.type] as? FileAttributeType, fileType == .typeSymbolicLink {
                throw ImportError.unsafeArchivePath(itemURL.lastPathComponent)
            }
            let resolved = itemURL.standardizedFileURL.resolvingSymlinksInPath()
            if resolved.path != canonicalRoot.path && !resolved.path.hasPrefix(canonicalPrefix) {
                throw ImportError.unsafeArchivePath(itemURL.lastPathComponent)
            }
        }
    }
}
