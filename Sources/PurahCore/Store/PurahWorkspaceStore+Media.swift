// Sources/PurahCore/Store/PurahWorkspaceStore+Media.swift
import Foundation

/// Live media/plugin feed state and cached `ScopedPluginStorage` display
/// settings, backed by the `@Observable` `PurahMediaDisplayStore` sub-store.
extension PurahWorkspaceStore {
    // MARK: - Media & Plugin Feed Forwarding Properties

    package var _calendarEvents: [CalendarEventItem] {
        get { mediaDisplay.calendarEvents }
        set { mediaDisplay.calendarEvents = newValue }
    }

    package var _todos: [TodoItem] {
        get { mediaDisplay.todos }
        set { mediaDisplay.todos = newValue }
    }

    package var _musicTrack: MusicTrackInfo {
        get { mediaDisplay.musicTrack }
        set { mediaDisplay.musicTrack = newValue }
    }

    package var _shelfFiles: [ShelfFileItem] {
        get { mediaDisplay.shelfFiles }
        set { mediaDisplay.shelfFiles = newValue }
    }

    package var _quickNote: NoteContent {
        get { mediaDisplay.quickNote }
        set { mediaDisplay.quickNote = newValue }
    }

    public var isUsingRealCalendar: Bool {
        get { mediaDisplay.isUsingRealCalendar }
        set { mediaDisplay.isUsingRealCalendar = newValue }
    }

    public var isUsingRealReminders: Bool {
        get { mediaDisplay.isUsingRealReminders }
        set { mediaDisplay.isUsingRealReminders = newValue }
    }

    /// Every plugin-storage write bumps the observation revision; layout
    /// settings (chip caps, vitals decomposition, overflow strategy…) also
    /// change the resolved pagination/layout, so the caches must not survive
    /// the write. Keeping both in one helper means a new setting can never
    /// drift into "updates the view but serves a stale layout".
    func bumpPluginStorageRevision() {
        mediaDisplay.pluginStorageRevision &+= 1
        invalidateLayoutCache()
    }

    func primePluginSettingCaches() {
        mediaDisplay.resetSettingCaches()
        _ = _isVitalsDecomposed
        _ = _vitalsEnabledMetrics
        _ = _vitalsThresholds
        _ = _vitalsBatteryAlertConfig
        _ = _scriptsEnabledActionIds
        _ = _aiRolePresets
        _ = _aiPlaybooks
    }

    // MARK: - Plugin-Scoped Display Settings

    public var calendarScope: CalendarTimeScope {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "scope", as: CalendarTimeScope.self) ?? .today
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "scope")
        }
    }

    public var remindersScope: RemindersScope {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            return storage.codable(forKey: "scope", as: RemindersScope.self) ?? .allIncomplete
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "scope")
        }
    }

    public var calendarMaxRailEvents: Int {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailEvents")
            return val > 0 ? val : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailEvents")
        }
    }

    public var todoMaxRailTasks: Int {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailTodos")
            return val > 0 ? val : 6
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "todo", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailTodos")
        }
    }

    public var clipboardMaxRailItems: Int {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailItems")
            return val > 0 ? val : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: userDefaults)
            storage.set(max(newValue, 1), forKey: "maxRailItems")
        }
    }

    public var aiMaxRailRoles: Int {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            let val = storage.int(forKey: "maxRailRoles")
            return val > 0 ? min(max(val, 2), 8) : 4
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.set(min(max(newValue, 2), 8), forKey: "maxRailRoles")
        }
    }

    public var isMusicWaveformAnimationEnabled: Bool {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "music", defaults: userDefaults)
            if let codableVal = storage.codable(forKey: "isWaveformAnimationEnabled", as: Bool.self) {
                return codableVal
            }
            if storage.string(forKey: "isWaveformAnimationEnabled") != nil {
                return storage.bool(forKey: "isWaveformAnimationEnabled")
            }
            return true
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "music", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "isWaveformAnimationEnabled")
        }
    }

    public var calendarOverflowStrategy: CalendarOverflowStrategy {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "overflowStrategy", as: CalendarOverflowStrategy.self) ?? .smartFold
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "overflowStrategy")
        }
    }

    public var calendarAlertLeadTime: CalendarAlertLeadTime {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            return storage.codable(forKey: "alertLeadTime", as: CalendarAlertLeadTime.self) ?? .fifteenMinutes
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "calendar", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "alertLeadTime")
        }
    }

    package var _isVitalsDecomposed: Bool {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedVitalsDecomposed { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: Bool
            if storage.string(forKey: "isDecomposed") != nil {
                resolved = storage.bool(forKey: "isDecomposed")
            } else if userDefaults.object(forKey: "purah.vitals.isDecomposed") != nil {
                resolved = userDefaults.bool(forKey: "purah.vitals.isDecomposed")
            } else {
                resolved = false
            }
            mediaDisplay.cachedVitalsDecomposed = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedVitalsDecomposed = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    package var _vitalsEnabledMetrics: [VitalsMetricType] {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedVitalsEnabledMetrics { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: [VitalsMetricType]
            if let metrics = storage.codable(forKey: "enabledMetrics", as: [VitalsMetricType].self) {
                resolved = metrics
            } else if let arr = userDefaults.stringArray(forKey: "purah.vitals.enabledMetrics") {
                let parsed = arr.compactMap { VitalsMetricType(rawValue: $0) }
                resolved = parsed.isEmpty ? [.cpu, .ram, .gpu] : parsed
            } else {
                resolved = [.cpu, .ram, .gpu]
            }
            mediaDisplay.cachedVitalsEnabledMetrics = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedVitalsEnabledMetrics = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledMetrics")
            refreshLiveVitalsBreaches()
        }
    }
    package var _vitalsThresholds: VitalsColorThresholds {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedVitalsThresholds { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved: VitalsColorThresholds
            if let thresh = storage.codable(forKey: "thresholds", as: VitalsColorThresholds.self) {
                resolved = thresh
            } else if let data = userDefaults.data(forKey: "purah.vitals.thresholds"),
               let decoded = try? JSONDecoder().decode(VitalsColorThresholds.self, from: data) {
                resolved = decoded
            } else {
                resolved = VitalsColorThresholds()
            }
            mediaDisplay.cachedVitalsThresholds = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedVitalsThresholds = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "thresholds")
            refreshLiveVitalsBreaches()
        }
    }
    package var _vitalsBatteryAlertConfig: BatteryChargeAlertConfig {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedVitalsBatteryAlertConfig { return cached }
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            let resolved = storage.codable(
                forKey: "batteryChargeAlertConfig",
                as: BatteryChargeAlertConfig.self
            ) ?? BatteryChargeAlertConfig()
            mediaDisplay.cachedVitalsBatteryAlertConfig = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedVitalsBatteryAlertConfig = newValue
            let storage = ScopedPluginStorage(pluginId: "vitals", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "batteryChargeAlertConfig")
            refreshLiveVitalsBreaches()
        }
    }

    /// Test seam for deterministic alert enumeration. Production reads the
    /// live singleton; alert tests inject a known breach.
    package var _vitalsMetricsOverride: HardwareVitalsInfo? {
        get { mediaDisplay.vitalsMetricsOverride }
        set { mediaDisplay.vitalsMetricsOverride = newValue }
    }
    package var _isScriptsDecomposed: Bool {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            if storage.string(forKey: "isDecomposed") != nil {
                return storage.bool(forKey: "isDecomposed")
            }
            if userDefaults.object(forKey: "purah.scripts.isDecomposed") != nil {
                return userDefaults.bool(forKey: "purah.scripts.isDecomposed")
            }
            return true
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    package var _scriptsEnabledActionIds: [String] {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedScriptsEnabledActionIds { return cached }
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            let resolved: [String]
            if let ids = storage.codable(forKey: "enabledActionIds", as: [String].self) {
                resolved = ids
            } else {
                resolved = userDefaults.stringArray(forKey: "purah.scripts.enabledActionIds") ?? []
            }
            mediaDisplay.cachedScriptsEnabledActionIds = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedScriptsEnabledActionIds = newValue
            let storage = ScopedPluginStorage(pluginId: "scripts", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledActionIds")
        }
    }
    public var _isAIDecomposed: Bool {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            if storage.string(forKey: "isDecomposed") != nil {
                return storage.bool(forKey: "isDecomposed")
            }
            if userDefaults.object(forKey: "purah.ai.isDecomposed") != nil {
                return userDefaults.bool(forKey: "purah.ai.isDecomposed")
            }
            return false
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.set(newValue, forKey: "isDecomposed")
        }
    }
    public var _aiRolePresets: [AIRolePreset] {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedAIRolePresets { return cached }
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            let resolved: [AIRolePreset]
            if let presets = storage.codable(forKey: "rolePresets", as: [AIRolePreset].self) {
                resolved = presets
            } else if let data = userDefaults.data(forKey: "purah.ai.rolePresets"),
               let decoded = try? JSONDecoder().decode([AIRolePreset].self, from: data) {
                resolved = decoded
            } else {
                resolved = AIRolePreset.defaultPresets
            }
            mediaDisplay.cachedAIRolePresets = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedAIRolePresets = newValue
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "rolePresets")
            let enabledActionTypes = newValue.filter(\.isEnabled).compactMap { AIQuickActionType(rawValue: $0.id) }
            storage.setCodable(enabledActionTypes, forKey: "enabledActions")
        }
    }
    public var _aiEnabledActions: [AIQuickActionType] {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            if let actions = storage.codable(forKey: "enabledActions", as: [AIQuickActionType].self) {
                return actions
            }
            if let arr = userDefaults.stringArray(forKey: "purah.ai.enabledActions") {
                let parsed = arr.compactMap { AIQuickActionType(rawValue: $0) }
                if !parsed.isEmpty { return parsed }
            }
            return [.ask, .translate, .polish, .explainCode]
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "enabledActions")
            var currentPresets = self._aiRolePresets
            for i in currentPresets.indices {
                if let action = AIQuickActionType(rawValue: currentPresets[i].id) {
                    currentPresets[i].isEnabled = newValue.contains(action)
                }
            }
            mediaDisplay.cachedAIRolePresets = currentPresets
            storage.setCodable(currentPresets, forKey: "rolePresets")
        }
    }
    public var _aiPlaybooks: [AIPersonalPlaybook] {
        get {
            _ = mediaDisplay.pluginStorageRevision
            if let cached = mediaDisplay.cachedAIPlaybooks { return cached }
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            let resolved = storage.codable(forKey: "personalPlaybooksJSON", as: [AIPersonalPlaybook].self)
                ?? AIPersonalPlaybook.defaultBuiltInPlaybooks()
            mediaDisplay.cachedAIPlaybooks = resolved
            return resolved
        }
        set {
            bumpPluginStorageRevision()
            mediaDisplay.cachedAIPlaybooks = newValue
            let storage = ScopedPluginStorage(pluginId: "ai", defaults: userDefaults)
            storage.setCodable(newValue, forKey: "personalPlaybooksJSON")
        }
    }
    package var _terminalFontFamily: String {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            return storage.string(forKey: "fontFamily") ?? "Auto (Nerd Font)"
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            storage.set(newValue, forKey: "fontFamily")
        }
    }
    package var _terminalFontSize: Double {
        get {
            _ = mediaDisplay.pluginStorageRevision
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            let size = storage.double(forKey: "fontSize")
            return size > 0 ? size : 11.5
        }
        set {
            bumpPluginStorageRevision()
            let storage = ScopedPluginStorage(pluginId: "terminal", defaults: userDefaults)
            storage.set(newValue, forKey: "fontSize")
        }
    }

    public var scriptsEnabledActions: [ScriptActionItem] {
        let all = ScriptRunwayService.shared.actions
        let ids = _scriptsEnabledActionIds
        if ids.isEmpty {
            return all
        }
        let filtered = all.filter { ids.contains($0.id) }
        return filtered.isEmpty ? all : filtered
    }
}
