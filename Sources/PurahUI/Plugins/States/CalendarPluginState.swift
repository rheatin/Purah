// Sources/PurahUI/Plugins/States/CalendarPluginState.swift
import SwiftUI
import AppKit
import Foundation
import Observation
import EventKit
import PurahCore

/// Shared fallback copy resolver for new UX keys across utility/time/media/dev
/// pods until merged into the localization tables. Resolves localized values
/// automatically once keys land in `LocalizationTables`.
@MainActor
enum UtilityPodCopy {
    static func text(_ key: String, _ fallback: String) -> String {
        let resolved = LocalizationManager.shared.localized(key)
        return resolved == key ? fallback : resolved
    }

    static func format(_ key: String, _ fallback: String, _ args: any CVarArg...) -> String {
        String(format: text(key, fallback), arguments: args)
    }
}

@Observable
@MainActor
public final class CalendarPluginState: Sendable {
    public typealias EventFetcher = @Sendable (DateInterval) async -> [CalendarEventItem]

    public var events: [CalendarEventItem] {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    public var scope: CalendarTimeScope {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    public var alertStyle: PluginAlertStyle
    public var alertLeadTime: CalendarAlertLeadTime
    /// Unified mode authority (Base semantics): decomposed rail chips vs the
    /// single composite drawer. `overflowStrategy` stays pinned to .smartFold.
    public var isDecomposed: Bool {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    public var overflowStrategy: CalendarOverflowStrategy {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    public var maxRailEvents: Int {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    public var isUsingRealCalendar: Bool
    public var isSyncing: Bool
    public var acknowledgedAlertIds: Set<String>
    public var lastAlertTick: Date
    /// Calendar identifiers hidden by the user's per-calendar visibility filter.
    public var hiddenCalendarIdentifiers: Set<String> {
        didSet {
            cachedSubItemHeaders = []
            cacheTimestamp = 0
        }
    }
    /// All known EventKit calendars (populated from `calendarService.availableCalendars()`).
    public var availableCalendars: [CalendarSourceInfo] = []

    // MARK: - In-drawer composer & filter panel state
    public var isShowingEventEditor: Bool = false
    public var editingEvent: CalendarEventItem? = nil
    public var isShowingCalendarFilter: Bool = false
    public var eventEditorError: String? = nil
    /// Monotonic focus trigger consumed by `purahAutoFocusTextField` when opening the event editor.
    public var editorFocusTrigger: Int = 0

    public let storage: any PurahPluginStorage
    public let calendarService: SystemCalendarSyncService

    @ObservationIgnored public var cachedSubItemHeaders: [(id: String, title: String)] = []
    @ObservationIgnored public var cacheTimestamp: TimeInterval = 0
    @ObservationIgnored public internal(set) var allEvents: [CalendarEventItem] = []
    @ObservationIgnored private var eventStoreObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncGeneration: UInt64 = 0
    @ObservationIgnored private weak var boundStore: PurahWorkspaceStore?
    @ObservationIgnored private let eventFetcher: EventFetcher
    /// Calendar permission probe. Tests inject a fixed status so a sync never
    /// depends on the developer machine's TCC state (granted machines took the
    /// async EventKit path and made the rebuild assertions timing-dependent).
    @ObservationIgnored private let permissionStatus: @MainActor () -> AccessStatus

    public var calendarScope: CalendarTimeScope {
        get { scope }
        set { scope = newValue }
    }

    public init(
        storage: any PurahPluginStorage = ScopedPluginStorage(pluginId: "calendar"),
        calendarService: SystemCalendarSyncService = .shared,
        permissionStatus: (@MainActor () -> AccessStatus)? = nil,
        eventFetcher: EventFetcher? = nil
    ) {
        self.storage = storage
        self.calendarService = calendarService
        self.permissionStatus = permissionStatus ?? {
            calendarService.isAuthorized ? .authorized : PermissionManager.status(from: EKEventStore.authorizationStatus(for: .event))
        }
        self.eventFetcher = eventFetcher ?? { interval in
            await CalendarPluginState.fetchEventKitEvents(in: interval)
        }
        self.scope = storage.codable(forKey: "scope", as: CalendarTimeScope.self) ?? .today
        // A declaration, not a setting: the person's choice lives in the
        // store's per-pod map. `mount` migrates the old plugin-scoped key once.
        self.alertStyle = .sonarWave
        self.alertLeadTime = storage.codable(forKey: "alertLeadTime", as: CalendarAlertLeadTime.self) ?? .fifteenMinutes
        if storage.string(forKey: "isDecomposed") != nil {
            self.isDecomposed = storage.bool(forKey: "isDecomposed")
        } else {
            // Legacy migration: continuousStream meant the composite mode. An
            // absent strategy now means composite too.
            self.isDecomposed = (storage.codable(forKey: "overflowStrategy", as: CalendarOverflowStrategy.self) ?? .continuousStream) != .continuousStream
        }
        self.overflowStrategy = storage.codable(forKey: "overflowStrategy", as: CalendarOverflowStrategy.self) ?? .continuousStream
        let savedMax = storage.int(forKey: "maxRailEvents")
        self.maxRailEvents = (savedMax > 0) ? savedMax : 4
        self.isUsingRealCalendar = false
        self.isSyncing = false
        self.acknowledgedAlertIds = []
        self.lastAlertTick = Date()
        let savedHidden = storage.codable(forKey: "hiddenCalendarIdentifiers", as: Set<String>.self) ?? []
        self.hiddenCalendarIdentifiers = savedHidden
        let loadedEvents = storage.codable(forKey: "events", as: [CalendarEventItem].self) ?? Self.defaultEvents()
        self.allEvents = loadedEvents
        self.events = Self.filterEvents(loadedEvents, hiddenIdentifiers: savedHidden)
        self.availableCalendars = calendarService.availableCalendars()
    }

    public func load() {
        if let savedScope = storage.codable(forKey: "scope", as: CalendarTimeScope.self) {
            self.scope = savedScope
        }
        if let savedLead = storage.codable(forKey: "alertLeadTime", as: CalendarAlertLeadTime.self) {
            self.alertLeadTime = savedLead
        }
        if let savedStrategy = storage.codable(forKey: "overflowStrategy", as: CalendarOverflowStrategy.self) {
            self.overflowStrategy = savedStrategy
        }
        let savedMax = storage.int(forKey: "maxRailEvents")
        if savedMax > 0 {
            self.maxRailEvents = savedMax
        }
        if let savedHidden = storage.codable(forKey: "hiddenCalendarIdentifiers", as: Set<String>.self) {
            self.hiddenCalendarIdentifiers = savedHidden
        }
        if let savedEvents = storage.codable(forKey: "events", as: [CalendarEventItem].self) {
            self.allEvents = savedEvents
            self.events = Self.filterEvents(savedEvents, hiddenIdentifiers: hiddenCalendarIdentifiers)
        }
        refreshAvailableCalendars()
    }

    public func save() {
        storage.setCodable(scope, forKey: "scope")
        storage.setCodable(alertLeadTime, forKey: "alertLeadTime")
        storage.set(isDecomposed, forKey: "isDecomposed")
        storage.setCodable(overflowStrategy, forKey: "overflowStrategy")
        storage.set(maxRailEvents, forKey: "maxRailEvents")
        storage.setCodable(hiddenCalendarIdentifiers, forKey: "hiddenCalendarIdentifiers")
        storage.setCodable(allEvents.isEmpty ? events : allEvents, forKey: "events")
    }

    // MARK: - Per-Calendar Visibility Filters

    public static func filterEvents(
        _ events: [CalendarEventItem],
        hiddenIdentifiers: Set<String>
    ) -> [CalendarEventItem] {
        guard !hiddenIdentifiers.isEmpty else { return events }
        return events.filter { event in
            if let calId = event.calendarIdentifier, !calId.isEmpty, hiddenIdentifiers.contains(calId) {
                return false
            }
            if hiddenIdentifiers.contains(event.calendarTitle) {
                return false
            }
            return true
        }
    }

    /// Events currently visible after applying `hiddenCalendarIdentifiers`.
    public var visibleEvents: [CalendarEventItem] {
        Self.filterEvents(events, hiddenIdentifiers: hiddenCalendarIdentifiers)
    }

    /// True when events exist in the active scope, but every single one is hidden
    /// by the user's per-calendar visibility filter.
    public var allEventsHiddenByFilter: Bool {
        events.isEmpty && !allEvents.isEmpty && !hiddenCalendarIdentifiers.isEmpty
    }

    /// Number of events in the current scope excluded by `hiddenCalendarIdentifiers`.
    public var hiddenEventCount: Int {
        max(allEvents.count - events.count, 0)
    }

    /// Calendars available for visibility filtering — prefers real EventKit
    /// calendars and falls back to calendars observed on loaded/sample events.
    public var filterableCalendars: [CalendarSourceInfo] {
        if !availableCalendars.isEmpty {
            return availableCalendars
        }
        var seen = Set<String>()
        var derived: [CalendarSourceInfo] = []
        let sourceEvents = allEvents.isEmpty ? events : allEvents
        for event in sourceEvents {
            let key = event.filterCalendarKey
            if seen.insert(key).inserted {
                derived.append(
                    CalendarSourceInfo(
                        id: key,
                        title: event.calendarTitle,
                        colorHex: event.colorHex,
                        allowsContentModifications: true,
                        isSubscribed: false,
                        isDefault: derived.isEmpty
                    )
                )
            }
        }
        return derived
    }

    public var writableCalendars: [CalendarSourceInfo] {
        availableCalendars.filter(\.allowsContentModifications)
    }

    public func isCalendarHidden(_ identifier: String) -> Bool {
        hiddenCalendarIdentifiers.contains(identifier)
    }

    public func refreshAvailableCalendars() {
        let fetched = calendarService.availableCalendars()
        if !fetched.isEmpty || calendarService.isAuthorized {
            availableCalendars = fetched
        }
    }

    public func setCalendarHidden(
        _ hidden: Bool,
        identifier: String,
        store: PurahWorkspaceStore? = nil
    ) {
        if hidden {
            hiddenCalendarIdentifiers.insert(identifier)
        } else {
            hiddenCalendarIdentifiers.remove(identifier)
        }
        applyVisibilityFilter(into: store)
    }

    public func toggleCalendarVisibility(
        identifier: String,
        store: PurahWorkspaceStore? = nil
    ) {
        setCalendarHidden(!isCalendarHidden(identifier), identifier: identifier, store: store)
    }

    public func showAllCalendars(store: PurahWorkspaceStore? = nil) {
        hiddenCalendarIdentifiers.removeAll()
        applyVisibilityFilter(into: store)
    }

    private func applyVisibilityFilter(into store: PurahWorkspaceStore? = nil) {
        let backing = allEvents.isEmpty ? events : allEvents
        let filtered = Self.filterEvents(backing, hiddenIdentifiers: hiddenCalendarIdentifiers)
        let previousIds = self.events.map(\.id)
        let newIds = filtered.map(\.id)
        self.events = filtered
        save()
        let targetStore = store ?? boundStore
        if let targetStore {
            targetStore._calendarEvents = filtered
            targetStore.invalidateLayoutCache()
            if previousIds != newIds {
                targetStore.onWindowsRebuildNeeded?()
            }
        }
    }

    // MARK: - In-Drawer Event Editor & CRUD

    public func openNewEventEditor() {
        refreshAvailableCalendars()
        editingEvent = nil
        eventEditorError = nil
        isShowingCalendarFilter = false
        isShowingEventEditor = true
        editorFocusTrigger &+= 1
    }

    public func openEditEventEditor(_ event: CalendarEventItem) {
        refreshAvailableCalendars()
        editingEvent = event
        eventEditorError = nil
        isShowingCalendarFilter = false
        isShowingEventEditor = true
        editorFocusTrigger &+= 1
    }

    public func closeEventEditor() {
        isShowingEventEditor = false
        editingEvent = nil
        eventEditorError = nil
    }

    @discardableResult
    public func createEvent(
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        calendarIdentifier: String? = nil,
        calendarTitle: String? = nil,
        store: PurahWorkspaceStore? = nil
    ) throws -> CalendarEventItem {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw AIActionWriteError.saveFailed("Event title cannot be empty.")
        }
        let resolvedEnd = end > start ? end : start.addingTimeInterval(allDay ? 86_400 : 3600)
        let trimmedLocation = location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedLocation = (trimmedLocation?.isEmpty == false) ? trimmedLocation : nil
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil

        let identifier = try calendarService.createEvent(
            title: trimmedTitle,
            start: start,
            end: resolvedEnd,
            allDay: allDay,
            notes: cleanedNotes,
            calendarTitle: calendarTitle,
            location: cleanedLocation,
            calendarIdentifier: calendarIdentifier
        )

        let matchedCalendar = availableCalendars.first { cal in
            if let calendarIdentifier, !calendarIdentifier.isEmpty {
                return cal.id == calendarIdentifier
            }
            if let calendarTitle, !calendarTitle.isEmpty {
                return cal.title.compare(calendarTitle, options: .caseInsensitive) == .orderedSame
            }
            return cal.isDefault
        }

        let occurrenceId = "\(identifier)_\(Int(start.timeIntervalSince1970))"
        let created = CalendarEventItem(
            id: occurrenceId,
            title: trimmedTitle,
            location: cleanedLocation ?? "Apple Calendar",
            calendarTitle: matchedCalendar?.title ?? calendarTitle ?? "Calendar",
            calendarIdentifier: matchedCalendar?.id ?? calendarIdentifier,
            eventIdentifier: identifier,
            colorHex: matchedCalendar?.colorHex,
            url: cleanedNotes.flatMap { SystemCalendarSyncService.extractFirstURL(from: $0) }
                ?? cleanedLocation.flatMap { SystemCalendarSyncService.extractFirstURL(from: $0) },
            notes: cleanedNotes,
            startTime: start,
            endTime: resolvedEnd,
            isAllDay: allDay
        )

        var backing = allEvents.isEmpty ? events : allEvents
        backing.append(created)
        backing.sort(by: Self.eventOrder)
        allEvents = backing
        isUsingRealCalendar = true
        applyVisibilityFilter(into: store)
        return created
    }

    public func updateEvent(
        _ event: CalendarEventItem,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        calendarIdentifier: String? = nil,
        calendarTitle: String? = nil,
        store: PurahWorkspaceStore? = nil
    ) throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            throw AIActionWriteError.saveFailed("Event title cannot be empty.")
        }
        let resolvedEnd = end > start ? end : start.addingTimeInterval(allDay ? 86_400 : 3600)
        let trimmedLocation = location?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedLocation = (trimmedLocation?.isEmpty == false) ? trimmedLocation : nil
        let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedNotes = (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil

        let targetIdentifier = event.eventIdentifier ?? SystemCalendarSyncService.baseIdentifier(from: event.id)
        try calendarService.updateEvent(
            identifier: targetIdentifier,
            title: trimmedTitle,
            start: start,
            end: resolvedEnd,
            allDay: allDay,
            location: cleanedLocation,
            notes: cleanedNotes,
            calendarIdentifier: calendarIdentifier,
            calendarTitle: calendarTitle
        )

        let matchedCalendar = availableCalendars.first { cal in
            if let calendarIdentifier, !calendarIdentifier.isEmpty {
                return cal.id == calendarIdentifier
            }
            if let calendarTitle, !calendarTitle.isEmpty {
                return cal.title.compare(calendarTitle, options: .caseInsensitive) == .orderedSame
            }
            return false
        }

        var backing = allEvents.isEmpty ? events : allEvents
        if let idx = backing.firstIndex(where: { $0.id == event.id }) {
            backing[idx].title = trimmedTitle
            backing[idx].startTime = start
            backing[idx].endTime = resolvedEnd
            backing[idx].isAllDay = allDay
            backing[idx].location = cleanedLocation ?? "Apple Calendar"
            backing[idx].notes = cleanedNotes
            backing[idx].url = cleanedNotes.flatMap { SystemCalendarSyncService.extractFirstURL(from: $0) }
                ?? cleanedLocation.flatMap { SystemCalendarSyncService.extractFirstURL(from: $0) }
            if let matchedCalendar {
                backing[idx].calendarTitle = matchedCalendar.title
                backing[idx].calendarIdentifier = matchedCalendar.id
                backing[idx].colorHex = matchedCalendar.colorHex
            } else if let calendarTitle, !calendarTitle.isEmpty {
                backing[idx].calendarTitle = calendarTitle
            }
        }
        backing.sort(by: Self.eventOrder)
        allEvents = backing
        applyVisibilityFilter(into: store)
    }

    public func deleteEvent(
        _ event: CalendarEventItem,
        store: PurahWorkspaceStore? = nil
    ) throws {
        let targetIdentifier = event.eventIdentifier ?? SystemCalendarSyncService.baseIdentifier(from: event.id)
        try calendarService.deleteEvent(identifier: targetIdentifier)

        var backing = allEvents.isEmpty ? events : allEvents
        backing.removeAll { $0.id == event.id }
        allEvents = backing
        applyVisibilityFilter(into: store)
    }

    public func isAlertAcknowledged(id: String) -> Bool {
        acknowledgedAlertIds.contains(id)
    }

    public func acknowledgeAlert(id: String) {
        acknowledgedAlertIds.insert(id)
        // Unpersisted event ids would otherwise accumulate for the session.
        if acknowledgedAlertIds.count > 256 {
            let liveIDs = Set(events.map(\.id))
            acknowledgedAlertIds = acknowledgedAlertIds.filter { liveIDs.contains($0) }
        }
    }

    public func resetAcknowledgedAlerts() {
        acknowledgedAlertIds.removeAll()
    }

    /// The next actionable meeting: an ongoing non-all-day event first, then
    /// the earliest future one in the active calendar scope.
    ///
    /// All-day events stay in the agenda but can never be "next": they have no
    /// meaningful countdown start.
    public var upNextEvent: CalendarEventItem? {
        _ = lastAlertTick
        return resolveUpNextEvent(now: Date())
    }

    public func resolveUpNextEvent(now: Date = Date()) -> CalendarEventItem? {
        Self.resolveUpNextEvent(in: events, scope: scope, now: now)
    }

    public static func resolveUpNextEvent(
        in events: [CalendarEventItem],
        scope: CalendarTimeScope,
        now: Date
    ) -> CalendarEventItem? {
        let interval = scope.dateInterval(from: now)
        let candidates = events.filter { event in
            guard !event.isAllDay else { return false }
            let isOngoing = event.startTime <= now && now < event.endTime
            return isOngoing || interval.contains(event.startTime)
        }

        if let ongoing = candidates
            .filter({ $0.startTime <= now && now < $0.endTime })
            .min(by: eventOrder) {
            return ongoing
        }

        return candidates
            .filter { $0.startTime > now }
            .min(by: eventOrder)
    }

    /// The single ordering used by the rail: the Up-Next event first, then
    /// every remaining event by start time. The count still comes from the
    /// caller, so smart-fold's +N arithmetic does not change.
    public static func orderedForRail(
        _ events: [CalendarEventItem],
        scope: CalendarTimeScope,
        now: Date
    ) -> [CalendarEventItem] {
        let upNext = resolveUpNextEvent(in: events, scope: scope, now: now)
        let rest = events
            .filter { $0.id != upNext?.id }
            .sorted(by: eventOrder)
        return upNext.map { [$0] + rest } ?? rest
    }

    public var upNextCountdownText: String? {
        _ = lastAlertTick
        return upNextCountdownText(at: Date())
    }

    public func upNextCountdownText(at now: Date) -> String? {
        guard let event = resolveUpNextEvent(now: now) else { return nil }
        return Self.countdownText(for: event, now: now)
    }

    public static func countdownText(for event: CalendarEventItem, now: Date) -> String {
        if event.startTime <= now && now < event.endTime {
            return "calendar.countdown.now".localized
        }

        let seconds = max(event.startTime.timeIntervalSince(now), 0)
        guard seconds >= 60 else {
            return "calendar.countdown.lessThanMinute".localized
        }

        let totalMinutes = max(Int(ceil(seconds / 60.0)), 1)
        if totalMinutes < 60 {
            return String(format: "calendar.countdown.minutes".localized, totalMinutes)
        }
        if totalMinutes < 1_440 {
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            if minutes == 0 {
                return String(format: "calendar.countdown.hours".localized, hours)
            }
            return String(format: "calendar.countdown.hoursMinutes".localized, hours, minutes)
        }
        return String(format: "calendar.countdown.days".localized, totalMinutes / 1_440)
    }

    /// A 0...1 rail fill: now is full, and an event four hours or more away is
    /// empty. The composite rail uses this with the shared telemetry colours.
    public func upNextRailRatio(at now: Date) -> Double {
        guard let event = resolveUpNextEvent(now: now) else { return 0 }
        if event.startTime <= now && now < event.endTime { return 1 }
        let horizon: TimeInterval = 4 * 60 * 60
        let remaining = max(event.startTime.timeIntervalSince(now), 0)
        return max(0, 1 - min(remaining / horizon, 1))
    }

    /// Advances the calendar's display clock. Delivery belongs to the host's
    /// single alert monitor, which enumerates the store's calendar mirror.
    public func checkUpcomingAlerts(store: PurahWorkspaceStore? = nil, now: Date = Date()) {
        _ = store ?? boundStore
        self.lastAlertTick = now
    }

    public func loadSampleEvents(into store: PurahWorkspaceStore? = nil) {
        let targetStore = store ?? boundStore
        let sample = Self.defaultEvents(for: self.scope)
        self.allEvents = sample
        let filtered = Self.filterEvents(sample, hiddenIdentifiers: hiddenCalendarIdentifiers)
        self.events = filtered
        self.isUsingRealCalendar = false
        self.save()
        if let targetStore {
            targetStore.isUsingRealCalendar = false
            targetStore._calendarEvents = filtered
            targetStore.invalidateLayoutCache()
            targetStore.onWindowsRebuildNeeded?()
        }
    }

    @ObservationIgnored private var lastSyncCompletedAt: Date?

    @discardableResult
    public func syncEventsIfStale(
        into store: PurahWorkspaceStore? = nil,
        minInterval: TimeInterval = 15,
        now: Date = Date()
    ) -> Task<Void, Never>? {
        if !events.isEmpty,
           let last = lastSyncCompletedAt,
           now.timeIntervalSince(last) < minInterval {
            return nil
        }
        return syncEvents(into: store)
    }

    @discardableResult
    public func syncEvents(
        into store: PurahWorkspaceStore? = nil,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) -> Task<Void, Never>? {
        if let store {
            self.boundStore = store
        }
        let targetStore = store ?? boundStore

        isSyncing = true
        let currentScope = self.scope
        let interval = currentScope.dateInterval(from: Date())

        let status = permissionStatus()
        guard status.isGranted else {
            isUsingRealCalendar = false
            targetStore?.isUsingRealCalendar = false
            isSyncing = false
            lastSyncCompletedAt = Date()
            let sample = Self.defaultEvents(for: currentScope)
            self.allEvents = sample
            let filtered = Self.filterEvents(sample, hiddenIdentifiers: hiddenCalendarIdentifiers)
            let previousIds = self.events.map(\.id)
            let newIds = filtered.map(\.id)
            let hasChanged = previousIds != newIds
            if hasChanged || self.events.isEmpty {
                self.events = filtered
                targetStore?._calendarEvents = filtered
                self.save()
                targetStore?.invalidateLayoutCache()
            }
            if hasChanged {
                targetStore?.onWindowsRebuildNeeded?()
            }
            completion?()
            return nil
        }

        lastSyncCompletedAt = Date()
        refreshAvailableCalendars()
        syncTask?.cancel()
        syncGeneration &+= 1
        let currentGen = syncGeneration
        let eventFetcher = self.eventFetcher

        syncTask = Task.detached(priority: .userInitiated) { [weak self] in
            let deduplicated = await eventFetcher(interval)

            await MainActor.run { [weak self] in
                guard let self else { return }
                guard currentGen == self.syncGeneration else { return }
                self.allEvents = deduplicated
                let filtered = Self.filterEvents(deduplicated, hiddenIdentifiers: self.hiddenCalendarIdentifiers)
                let previousIds = self.events.map(\.id)
                let newIds = filtered.map(\.id)
                let hasChanged = previousIds != newIds

                self.events = filtered
                self.isUsingRealCalendar = true
                self.isSyncing = false
                self.refreshAvailableCalendars()
                self.save()
                if let targetStore = self.boundStore {
                    targetStore.calendarScope = currentScope
                    targetStore.isUsingRealCalendar = true
                    targetStore._calendarEvents = filtered
                    targetStore.invalidateLayoutCache()
                    if hasChanged {
                        targetStore.onWindowsRebuildNeeded?()
                    }
                }
                completion?()
            }
        }
        return syncTask
    }

    public func mount(store: PurahWorkspaceStore) {
        self.boundStore = store
        migrateLegacyAlertStyle(into: store)
        if !store._calendarEvents.isEmpty && self.events.isEmpty {
            self.events = store._calendarEvents
        }
        if eventStoreObserver == nil {
            eventStoreObserver = NotificationCenter.default.addObserver(
                forName: .EKEventStoreChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.syncEvents {
                        self?.checkUpcomingAlerts()
                    }
                }
            }
        }
        syncEvents(into: store) { [weak self] in
            self?.checkUpcomingAlerts()
        }
    }

    /// The style pills on the calendar's own settings page used to write a
    /// plugin-scoped key. That value was the person's choice, not the plugin's
    /// declaration, so it moves into the store's per-pod map — once. The key is
    /// removed either way, otherwise a choice made later in the Alerts card
    /// would be overwritten by this stale copy on the next mount.
    private func migrateLegacyAlertStyle(into store: PurahWorkspaceStore) {
        guard let legacy = storage.codable(forKey: "alertStyle", as: PluginAlertStyle.self) else { return }
        if store.podAlertStyles["calendar"] == nil, legacy != .off {
            store.setAlertStyle(legacy, forPodId: "calendar")
        }
        storage.removeObject(forKey: "alertStyle")
    }

    public func unmount(store: PurahWorkspaceStore) {
        if let obs = eventStoreObserver {
            NotificationCenter.default.removeObserver(obs)
            eventStoreObserver = nil
        }
        syncTask?.cancel()
        syncTask = nil
        save()
        if boundStore === store {
            boundStore = nil
        }
    }

    public static func defaultEvents(for scope: CalendarTimeScope = .today) -> [CalendarEventItem] {
        let cal = Calendar.current
        let today = Date()
        let d1 = cal.date(bySettingHour: 10, minute: 0, second: 0, of: today) ?? today
        let d2 = cal.date(bySettingHour: 11, minute: 30, second: 0, of: today) ?? today
        let d3 = cal.date(bySettingHour: 14, minute: 0, second: 0, of: today) ?? today
        let d4 = cal.date(bySettingHour: 15, minute: 0, second: 0, of: today) ?? today

        var list = [
            CalendarEventItem(id: "default-event-1", title: "Architecture Review", location: "Central Workshop", notes: "Review cross-process rail synchronization and zero-copy Metal framebuffer pipeline.", startTime: d1, endTime: d2),
            CalendarEventItem(id: "default-event-2", title: "Environmental Monitoring", location: "Observation Station", notes: "Inspect thermal dissipation logs, battery health stats, and ambient light sensors.", startTime: d3, endTime: d4)
        ]

        if scope == .next7Days || scope == .thisWeek || scope == .thisMonth {
            if let d5 = cal.date(byAdding: .day, value: 1, to: d1), let d6 = cal.date(byAdding: .day, value: 1, to: d2) {
                list.append(CalendarEventItem(id: "default-event-3", title: "Kernel Sprint Standup", location: "Design Lab", notes: "Daily sync on Mach kernel thread priority and AppKit window level management.", startTime: d5, endTime: d6))
            }
            if let d7 = cal.date(byAdding: .day, value: 2, to: d3), let d8 = cal.date(byAdding: .day, value: 2, to: d4) {
                list.append(CalendarEventItem(id: "default-event-4", title: "Purah Pad UI Polish", location: "Virtual Studio", url: URL(string: "https://zoom.us/j/999"), notes: "Refine spring deceleration curves, haptic feedback profiles, and safe edge corridors.", startTime: d7, endTime: d8))
            }
        }
        if scope == .thisMonth {
            if let d9 = cal.date(byAdding: .day, value: 10, to: d1), let d10 = cal.date(byAdding: .day, value: 10, to: d2) {
                list.append(CalendarEventItem(id: "default-event-5", title: "WWDC Keynote Debrief", location: "Apple Park", notes: "Deep dive on latest macOS ergonomics, system services, and dynamic attention APIs.", startTime: d9, endTime: d10))
            }
        }
        return list
    }

    private static func eventOrder(_ lhs: CalendarEventItem, _ rhs: CalendarEventItem) -> Bool {
        if lhs.startTime != rhs.startTime { return lhs.startTime < rhs.startTime }
        if lhs.endTime != rhs.endTime { return lhs.endTime < rhs.endTime }
        return lhs.id < rhs.id
    }

    private nonisolated static func fetchEventKitEvents(in interval: DateInterval) async -> [CalendarEventItem] {
        let backgroundStore = EKEventStore()
        backgroundStore.refreshSourcesIfNecessary()
        let allCalendars = backgroundStore.calendars(for: .event)
        let predicate = backgroundStore.predicateForEvents(
            withStart: interval.start,
            end: interval.end,
            calendars: allCalendars.isEmpty ? nil : allCalendars
        )
        let ekEvents = backgroundStore.events(matching: predicate)
        return SystemCalendarSyncService.processEvents(ekEvents)
    }
}
