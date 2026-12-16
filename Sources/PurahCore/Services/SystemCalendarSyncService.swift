// Sources/PurahCore/Services/SystemCalendarSyncService.swift
import Foundation
import EventKit
import Observation

@MainActor
public protocol CalendarWriteBackend: AnyObject {
    func availableCalendars() -> [CalendarSourceInfo]
    func fetchEvents(in interval: DateInterval) -> [CalendarEventItem]
    func createEvent(
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        location: String?,
        notes: String?,
        calendarIdentifier: String?,
        calendarTitle: String?
    ) throws -> String
    func updateEvent(
        identifier: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        location: String?,
        notes: String?,
        calendarIdentifier: String?,
        calendarTitle: String?
    ) throws
    func deleteEvent(identifier: String) throws
}

public extension CalendarWriteBackend {
    func availableCalendars() -> [CalendarSourceInfo] { [] }
    func fetchEvents(in interval: DateInterval) -> [CalendarEventItem] { [] }
    func createEvent(
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        location: String?,
        notes: String?,
        calendarIdentifier: String?,
        calendarTitle: String?
    ) throws -> String {
        throw AIActionWriteError.saveFailed("Calendar backend does not implement createEvent")
    }
    func updateEvent(
        identifier: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool,
        location: String?,
        notes: String?,
        calendarIdentifier: String?,
        calendarTitle: String?
    ) throws {
        throw AIActionWriteError.saveFailed("Calendar backend does not implement updateEvent")
    }
    func deleteEvent(identifier: String) throws {
        throw AIActionWriteError.saveFailed("Calendar backend does not implement deleteEvent")
    }
}

@Observable
@MainActor
public final class SystemCalendarSyncService {
    public static let shared: SystemCalendarSyncService = {
        if PurahWorkspaceStore.isTestingEnvironment {
            return SystemCalendarSyncService(permissionStatus: { .denied })
        }
        return SystemCalendarSyncService()
    }()

    private var eventStore: EKEventStore?
    @ObservationIgnored private var syncGeneration: UInt64 = 0
    public weak var boundStore: PurahWorkspaceStore?
    public private(set) var isSyncing: Bool = false
    public private(set) var lastSyncDate: Date?
    public private(set) var calendarCount: Int = 0

    @ObservationIgnored private let permissionStatus: @MainActor () -> AccessStatus
    @ObservationIgnored private let backend: (any CalendarWriteBackend)?

    public var isAuthorized: Bool {
        permissionStatus().isGranted
    }

    /// Extracts the underlying EventKit `eventIdentifier` from a composite
    /// occurrence ID (`"<eventIdentifier>_<unixTimestamp>"`).
    public static func baseIdentifier(from id: String) -> String {
        guard let underscore = id.lastIndex(of: "_") else { return id }
        let suffix = id[id.index(after: underscore)...]
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return id }
        return String(id[..<underscore])
    }

    /// Intentionally registers no `EKEventStoreChanged` observer.
    ///
    /// `CalendarPluginState` (the mounted pod) already observes that
    /// notification and owns the authoritative `events` array. Both sides used
    /// to observe it, so every calendar edit ran two EventKit queries and
    /// raced to write `store._calendarEvents`. The service stays a query layer
    /// driven by explicit `syncEvents(into:)` calls.
    public init(
        permissionStatus: @escaping @MainActor () -> AccessStatus = {
            PermissionManager.status(from: EKEventStore.authorizationStatus(for: .event))
        },
        backend: (any CalendarWriteBackend)? = nil
    ) {
        self.permissionStatus = permissionStatus
        self.backend = backend
    }

    /// Refreshes the underlying EventStore so permission changes take effect immediately
    public func resetStore() {
        self.eventStore = nil
    }

    /// Calculates normalized day elapsed progress (0.0 to 1.0)
    public func todayProgress(referenceDate: Date = Date()) -> Double {
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: referenceDate)
        guard let endOfDay = cal.date(byAdding: .day, value: 1, to: startOfDay) else {
            return 0.5
        }
        let totalSeconds = endOfDay.timeIntervalSince(startOfDay)
        let elapsed = referenceDate.timeIntervalSince(startOfDay)
        return min(max(elapsed / totalSeconds, 0.0), 1.0)
    }

    public func syncEvents(into store: PurahWorkspaceStore? = nil, scope: CalendarTimeScope? = nil) {
        if let store = store {
            self.boundStore = store
        }
        let targetStore = store ?? self.boundStore

        let status = permissionStatus()
        guard status.isGranted else {
            targetStore?.isUsingRealCalendar = false
            return
        }

        isSyncing = true
        let targetScope = scope ?? targetStore?.calendarScope ?? .today
        let interval = targetScope.dateInterval(from: Date())

        syncGeneration &+= 1
        let currentGen = syncGeneration

        let deduplicated: [CalendarEventItem]
        let fetchedCalendarCount: Int
        if let backend {
            deduplicated = backend.fetchEvents(in: interval)
            fetchedCalendarCount = backend.availableCalendars().count
        } else {
            let currentStore = writableStore()
            currentStore.refreshSourcesIfNecessary()

            let allCalendars = currentStore.calendars(for: .event)
            let predicate = currentStore.predicateForEvents(
                withStart: interval.start,
                end: interval.end,
                calendars: allCalendars.isEmpty ? nil : allCalendars
            )
            let events = currentStore.events(matching: predicate)
            deduplicated = Self.processEvents(events)
            fetchedCalendarCount = allCalendars.count
        }

        if currentGen == self.syncGeneration {
            if let targetStore = self.boundStore {
                targetStore.calendarScope = targetScope
                targetStore.isUsingRealCalendar = true
                targetStore._calendarEvents = deduplicated
            }
            self.calendarCount = fetchedCalendarCount
            self.lastSyncDate = Date()
            self.isSyncing = false
        }
    }

    /// Lists all available EventKit calendars (or injected backend calendars),
    /// with the system default calendar ordered first.
    public func availableCalendars() -> [CalendarSourceInfo] {
        guard permissionStatus().isGranted else { return [] }
        if let backend {
            return backend.availableCalendars()
        }
        let store = writableStore()
        let defaultId = store.defaultCalendarForNewEvents?.calendarIdentifier
        let items = store.calendars(for: .event).map { cal in
            CalendarSourceInfo(
                id: cal.calendarIdentifier,
                title: cal.title,
                colorHex: Self.hexString(from: cal.cgColor),
                allowsContentModifications: cal.allowsContentModifications,
                isSubscribed: cal.isSubscribed,
                isDefault: cal.calendarIdentifier == defaultId
            )
        }
        return items.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Destinations Save can offer, with the system default first.
    ///
    /// The default is what a draft with no named calendar has always gone into,
    /// and that is not always the calendar the person expects — the card shows
    /// this list precisely so the target is never a surprise after the fact.
    public func writableContainerTitles() -> [String] {
        guard permissionStatus().isGranted else {
            return []
        }
        if let backend {
            let writable = backend.availableCalendars().filter(\.allowsContentModifications)
            let sorted = writable.sorted { lhs, rhs in
                if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return sorted.map(\.title)
        }
        let store = writableStore()
        let names = store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .map(\.title)
            .sorted()
        guard let fallback = store.defaultCalendarForNewEvents?.title, names.contains(fallback) else {
            return names
        }
        return [fallback] + names.filter { $0 != fallback }
    }

    /// Writes one event. The pod refreshes itself from `EKEventStoreChanged`,
    /// which `save(commit:)` posts, so nothing here touches `boundStore`.
    ///
    /// A named calendar that cannot be written to is an error, never a silent
    /// fallback to the default: saving a work meeting into a personal calendar
    /// is not what the person asked for, and they would find out weeks later.
    @discardableResult
    public func createEvent(
        title: String,
        start: Date,
        end: Date? = nil,
        allDay: Bool = false,
        notes: String? = nil,
        calendarTitle: String? = nil,
        location: String? = nil,
        calendarIdentifier: String? = nil
    ) throws -> String {
        guard permissionStatus().isGranted else {
            throw AIActionWriteError.accessDenied
        }

        let resolvedEnd = end ?? start.addingTimeInterval(allDay ? 86_400 : 3600)
        if let backend {
            return try backend.createEvent(
                title: title,
                start: start,
                end: resolvedEnd,
                allDay: allDay,
                location: location,
                notes: notes,
                calendarIdentifier: calendarIdentifier,
                calendarTitle: calendarTitle
            )
        }

        let store = writableStore()
        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = resolvedEnd
        event.isAllDay = allDay
        event.location = location
        event.notes = notes

        let calendars = store.calendars(for: .event).filter(\.allowsContentModifications)
        if let calendarIdentifier, !calendarIdentifier.isEmpty {
            let match = calendars.first { $0.calendarIdentifier == calendarIdentifier }
            guard let match else {
                throw AIActionWriteError.noWritableContainer(calendarTitle ?? calendarIdentifier)
            }
            event.calendar = match
        } else if let calendarTitle, !calendarTitle.isEmpty {
            let match = calendars.first {
                $0.title.compare(calendarTitle, options: .caseInsensitive) == .orderedSame
            }
            guard let match else { throw AIActionWriteError.noWritableContainer(calendarTitle) }
            event.calendar = match
        } else {
            guard let fallback = store.defaultCalendarForNewEvents ?? calendars.first else {
                throw AIActionWriteError.noWritableContainer(nil)
            }
            event.calendar = fallback
        }

        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw AIActionWriteError.saveFailed(error.localizedDescription)
        }

        guard let identifier = event.eventIdentifier,
              AIActionWriteVerification.hasIdentifier(identifier),
              let fetched = store.event(withIdentifier: identifier),
              AIActionWriteVerification.matchesEvent(
                  expectedTitle: title,
                  expectedStart: start,
                  expectedAllDay: allDay,
                  fetchedTitle: fetched.title,
                  fetchedStart: fetched.startDate
              ) else {
            throw AIActionWriteError.unconfirmed(AIActionWriteVerification.eventUnconfirmedMessage)
        }
        return identifier
    }

    /// Updates an existing EventKit event (or delegates to the injected test backend).
    public func updateEvent(
        identifier: String,
        title: String,
        start: Date,
        end: Date,
        allDay: Bool = false,
        location: String? = nil,
        notes: String? = nil,
        calendarIdentifier: String? = nil,
        calendarTitle: String? = nil
    ) throws {
        guard permissionStatus().isGranted else {
            throw AIActionWriteError.accessDenied
        }

        let baseId = Self.baseIdentifier(from: identifier)
        if let backend {
            try backend.updateEvent(
                identifier: baseId,
                title: title,
                start: start,
                end: end,
                allDay: allDay,
                location: location,
                notes: notes,
                calendarIdentifier: calendarIdentifier,
                calendarTitle: calendarTitle
            )
            return
        }

        let store = writableStore()
        guard let event = store.event(withIdentifier: baseId) else {
            throw AIActionWriteError.saveFailed("Calendar event could not be found.")
        }

        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = allDay
        event.location = location
        event.notes = notes

        let writableCalendars = store.calendars(for: .event).filter(\.allowsContentModifications)
        if let calendarIdentifier, !calendarIdentifier.isEmpty {
            guard let match = writableCalendars.first(where: { $0.calendarIdentifier == calendarIdentifier }) else {
                throw AIActionWriteError.noWritableContainer(calendarTitle ?? calendarIdentifier)
            }
            event.calendar = match
        } else if let calendarTitle, !calendarTitle.isEmpty {
            guard let match = writableCalendars.first(where: {
                $0.title.compare(calendarTitle, options: .caseInsensitive) == .orderedSame
            }) else {
                throw AIActionWriteError.noWritableContainer(calendarTitle)
            }
            event.calendar = match
        }

        do {
            try store.save(event, span: .thisEvent, commit: true)
        } catch {
            throw AIActionWriteError.saveFailed(error.localizedDescription)
        }
    }

    /// Removes an EventKit event (or delegates to the injected test backend).
    public func deleteEvent(identifier: String) throws {
        guard permissionStatus().isGranted else {
            throw AIActionWriteError.accessDenied
        }

        let baseId = Self.baseIdentifier(from: identifier)
        if let backend {
            try backend.deleteEvent(identifier: baseId)
            return
        }

        let store = writableStore()
        guard let event = store.event(withIdentifier: baseId) else {
            throw AIActionWriteError.saveFailed("Calendar event could not be found.")
        }

        do {
            try store.remove(event, span: .thisEvent, commit: true)
        } catch {
            throw AIActionWriteError.saveFailed(error.localizedDescription)
        }
    }

    private func writableStore() -> EKEventStore {
        if let eventStore { return eventStore }
        let store = EKEventStore()
        eventStore = store
        return store
    }

    nonisolated public static func processEvents(_ events: [EKEvent]) -> [CalendarEventItem] {
        let mapped = events.map { ekEvent in
            var extractedURL = ekEvent.url
            if extractedURL == nil {
                let textToScan = "\(ekEvent.notes ?? "") \(ekEvent.location ?? "")"
                extractedURL = extractFirstURL(from: textToScan)
            }

            // Construct guaranteed unique ID per occurrence for recurring events
            let baseId = ekEvent.eventIdentifier ?? UUID().uuidString
            let occurrenceTimestamp = Int(ekEvent.startDate.timeIntervalSince1970)
            let uniqueId = "\(baseId)_\(occurrenceTimestamp)"

            let cleanedNotes = ekEvent.notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validNotes = (cleanedNotes?.isEmpty == false) ? cleanedNotes : nil

            return CalendarEventItem(
                id: uniqueId,
                title: ekEvent.title ?? "Untitled Event",
                location: ekEvent.location ?? "Apple Calendar",
                calendarTitle: ekEvent.calendar?.title ?? "Calendar",
                calendarIdentifier: ekEvent.calendar?.calendarIdentifier,
                eventIdentifier: ekEvent.eventIdentifier,
                colorHex: hexString(from: ekEvent.calendar?.cgColor),
                url: extractedURL,
                notes: validNotes,
                startTime: ekEvent.startDate,
                endTime: ekEvent.endDate,
                isAllDay: ekEvent.isAllDay
            )
        }

        // Deduplicate events by (normalized title + start timestamp) so synced accounts/invitations don't produce duplicate chips
        var seenKeys = Set<String>()
        return mapped
            .sorted(by: { $0.startTime < $1.startTime })
            .filter { event in
                seenKeys.insert("\(event.title.trimmingCharacters(in: .whitespacesAndNewlines))_\(Int(event.startTime.timeIntervalSince1970))").inserted
            }
    }

    nonisolated public static func hexString(from cgColor: CGColor?) -> String? {
        guard let cgColor, let components = cgColor.components, components.count >= 3 else {
            return nil
        }
        let r = Int(round(components[0] * 255.0))
        let g = Int(round(components[1] * 255.0))
        let b = Int(round(components[2] * 255.0))
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    nonisolated public static func extractFirstURL(from text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count))
        return matches.first?.url
    }
}
