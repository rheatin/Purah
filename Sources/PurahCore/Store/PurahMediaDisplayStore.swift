// Sources/PurahCore/Store/PurahMediaDisplayStore.swift
import Foundation
import Observation

/// Focused `@Observable` collaborator owning live media/plugin feed state
/// (now-playing track, calendar/todo/shelf/notes snapshots) and cached
/// plugin-scoped display settings.
///
/// Extracted from `PurahWorkspaceStore` so high-frequency media updates and
/// per-plugin display settings stay isolated from core rail layout state.
@Observable
@MainActor
public final class PurahMediaDisplayStore {
    // Live feed & compatibility shim backing storage
    package var calendarEvents: [CalendarEventItem]
    package var todos: [TodoItem]
    package var musicTrack: MusicTrackInfo = .empty
    package var shelfFiles: [ShelfFileItem] = []
    package var quickNote: NoteContent = .init()

    // Real-time synchronization flags
    public var isUsingRealCalendar: Bool = false
    public var isUsingRealReminders: Bool = false

    /// Internal revision tracker for observation propagation of decoupled
    /// `ScopedPluginStorage` writes.
    var pluginStorageRevision: Int = 0

    @ObservationIgnored var cachedVitalsDecomposed: Bool?
    @ObservationIgnored var cachedVitalsEnabledMetrics: [VitalsMetricType]?
    @ObservationIgnored var cachedVitalsThresholds: VitalsColorThresholds?
    @ObservationIgnored var cachedVitalsBatteryAlertConfig: BatteryChargeAlertConfig?
    @ObservationIgnored var cachedScriptsEnabledActionIds: [String]?
    @ObservationIgnored var cachedAIRolePresets: [AIRolePreset]?
    @ObservationIgnored var cachedAIPlaybooks: [AIPersonalPlaybook]?

    /// Test seam for deterministic alert enumeration. Production reads the
    /// live singleton; alert tests inject a known breach.
    @ObservationIgnored
    package var vitalsMetricsOverride: HardwareVitalsInfo?

    public init(
        calendarEvents: [CalendarEventItem]? = nil,
        todos: [TodoItem]? = nil
    ) {
        self.calendarEvents = calendarEvents ?? Self.defaultEvents()
        self.todos = todos ?? Self.defaultTodos()
    }

    func resetSettingCaches() {
        cachedVitalsDecomposed = nil
        cachedVitalsEnabledMetrics = nil
        cachedVitalsThresholds = nil
        cachedVitalsBatteryAlertConfig = nil
        cachedScriptsEnabledActionIds = nil
        cachedAIRolePresets = nil
        cachedAIPlaybooks = nil
    }

    static func defaultEvents() -> [CalendarEventItem] {
        let cal = Calendar.current
        let today = Date()
        let d1 = cal.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        let d2 = cal.date(bySettingHour: 11, minute: 30, second: 0, of: today) ?? today
        let d3 = cal.date(bySettingHour: 14, minute: 0, second: 0, of: today) ?? today
        let d4 = cal.date(bySettingHour: 15, minute: 0, second: 0, of: today) ?? today
        return [
            CalendarEventItem(id: "default-event-1", title: "Architecture Review", location: "Central Workshop", startTime: d1, endTime: d2),
            CalendarEventItem(id: "default-event-2", title: "Environmental Monitoring", location: "Observation Station", startTime: d3, endTime: d4)
        ]
    }

    static func defaultTodos() -> [TodoItem] {
        [
            TodoItem(title: "Calibrate left tactile edge sensor", isCompleted: true),
            TodoItem(title: "Update energy waveform telemetry", isCompleted: false),
            TodoItem(title: "Verify multi-display adaptive layout", isCompleted: false),
            TodoItem(title: "Tune Fitts Law flick threshold filtering", isCompleted: false)
        ]
    }
}
