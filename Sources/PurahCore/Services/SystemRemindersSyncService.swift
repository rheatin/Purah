// Sources/PurahCore/Services/SystemRemindersSyncService.swift
import Foundation
import EventKit
import Observation

/// Metadata for an available Apple Reminders list.
public struct ReminderListInfo: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let colorHex: String?
    public let isDefault: Bool

    public init(
        id: String,
        title: String,
        colorHex: String? = nil,
        isDefault: Bool = false
    ) {
        self.id = id
        self.title = title
        self.colorHex = colorHex
        self.isDefault = isDefault
    }
}

@MainActor
public protocol RemindersWriteBackend: AnyObject {
    func fetchReminders(scope: RemindersScope) async -> [TodoItem]
    func availableReminderLists() -> [ReminderListInfo]
    func createReminder(title: String) -> TodoItem?
    func createReminder(title: String, dueDate: Date?, listTitle: String?) -> TodoItem?
    func updateReminderTitle(baseIdentifier: String, title: String) -> Bool
    func updateReminderDueDate(baseIdentifier: String, dueDate: Date?) -> Bool
    func updateReminderList(baseIdentifier: String, listTitle: String) -> Bool
    func deleteReminder(baseIdentifier: String) -> Bool
    func toggleReminderCompletion(baseIdentifier: String) -> Bool
    func setReminderRecurrence(baseIdentifier: String, recurrence: TodoRecurrence?) -> Bool
}

public extension RemindersWriteBackend {
    func fetchReminders(scope: RemindersScope) async -> [TodoItem] { [] }
    func availableReminderLists() -> [ReminderListInfo] { [] }
    func createReminder(title: String) -> TodoItem? { nil }
    func createReminder(title: String, dueDate: Date?, listTitle: String?) -> TodoItem? {
        createReminder(title: title)
    }
    func updateReminderTitle(baseIdentifier: String, title: String) -> Bool { false }
    func updateReminderDueDate(baseIdentifier: String, dueDate: Date?) -> Bool { false }
    func updateReminderList(baseIdentifier: String, listTitle: String) -> Bool { false }
    func deleteReminder(baseIdentifier: String) -> Bool { false }
    func toggleReminderCompletion(baseIdentifier: String) -> Bool { false }
    func setReminderRecurrence(baseIdentifier: String, recurrence: TodoRecurrence?) -> Bool { false }
}

@Observable
@MainActor
public final class SystemRemindersSyncService {
    public static let shared: SystemRemindersSyncService = {
        if PurahWorkspaceStore.isTestingEnvironment {
            return SystemRemindersSyncService(permissionStatus: { .denied })
        }
        return SystemRemindersSyncService()
    }()

    @ObservationIgnored private lazy var eventStore = EKEventStore()
    @ObservationIgnored private var syncGeneration: UInt64 = 0
    public weak var boundStore: PurahWorkspaceStore?
    public private(set) var isSyncing: Bool = false
    public private(set) var lastSyncDate: Date?

    /// Reminders permission probe. Tests inject `.denied` or a mock backend so they
    /// never touch the user's real Reminders database.
    @ObservationIgnored private let permissionStatus: @MainActor () -> AccessStatus
    /// Optional injectable backend for unit testing EventKit write-back deterministically.
    @ObservationIgnored private let backend: (any RemindersWriteBackend)?

    public var isAuthorized: Bool {
        permissionStatus().isGranted
    }

    public static func baseIdentifier(from id: String) -> String {
        id.components(separatedBy: "_").first ?? id
    }

    /// Intentionally registers no `EKEventStoreChanged` observer.
    ///
    /// `TodoPluginState` (the mounted pod) already observes that notification
    /// and owns the authoritative `todos` array. Both sides used to observe it,
    /// so every Reminders edit ran two full EventKit fetches and raced to write
    /// `store._todos`. The service stays a stateless query layer.
    public init(
        permissionStatus: @escaping @MainActor () -> AccessStatus = {
            PermissionManager.status(from: EKEventStore.authorizationStatus(for: .reminder))
        },
        backend: (any RemindersWriteBackend)? = nil
    ) {
        self.permissionStatus = permissionStatus
        self.backend = backend
    }

    public func resetStore() {
        self.eventStore = EKEventStore()
    }

    public func fetchReminders(scope: RemindersScope = .allIncomplete) async -> [TodoItem] {
        let status = permissionStatus()
        guard status.isGranted else { return [] }

        if let backend {
            return await backend.fetchReminders(scope: scope)
        }

        eventStore.refreshSourcesIfNecessary()

        return await withCheckedContinuation { continuation in
            let predicate = eventStore.predicateForReminders(in: nil)
            eventStore.fetchReminders(matching: predicate) { ekReminders in
                Task { @MainActor in
                    guard let ekReminders = ekReminders else {
                        continuation.resume(returning: [])
                        return
                    }

                    let cal = Calendar.current
                    let today = Date()
                    let startOfToday = cal.startOfDay(for: today)
                    let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? today
                    let endOfWeek = cal.date(byAdding: .day, value: 7, to: startOfToday) ?? today

                    let filtered = ekReminders.filter { rem in
                        switch scope {
                        case .allIncomplete:
                            return !rem.isCompleted
                        case .completed:
                            return rem.isCompleted
                        case .dueToday:
                            guard !rem.isCompleted, let dueComp = rem.dueDateComponents, let dueDate = cal.date(from: dueComp) else {
                                return false
                            }
                            return dueDate >= startOfToday && dueDate <= endOfToday
                        case .dueThisWeek:
                            guard !rem.isCompleted, let dueComp = rem.dueDateComponents, let dueDate = cal.date(from: dueComp) else {
                                return false
                            }
                            return dueDate >= startOfToday && dueDate <= endOfWeek
                        }
                    }

                    let mapped = filtered.map { rem in
                        let dueDate = rem.dueDateComponents.flatMap { cal.date(from: $0) }
                        let baseId = rem.calendarItemIdentifier
                        let dueTimestamp = dueDate.map { Int($0.timeIntervalSince1970) } ?? 0
                        let uniqueId = dueTimestamp > 0 ? "\(baseId)_\(dueTimestamp)" : baseId

                        return TodoItem(
                            id: uniqueId,
                            title: rem.title ?? "Untitled Reminder",
                            listTitle: rem.calendar?.title ?? "Reminders",
                            listColorHex: SystemCalendarSyncService.hexString(from: rem.calendar?.cgColor),
                            dueDate: dueDate,
                            isCompleted: rem.isCompleted,
                            recurrence: Self.recurrence(from: rem.recurrenceRules)
                        )
                    }
                    continuation.resume(returning: mapped)
                }
            }
        }
    }

    public func syncReminders(into store: PurahWorkspaceStore? = nil, scope: RemindersScope? = nil) async {
        if let store = store {
            self.boundStore = store
        }
        let targetStore = store ?? self.boundStore

        let status = permissionStatus()
        guard status.isGranted else {
            targetStore?.isUsingRealReminders = false
            return
        }

        isSyncing = true
        syncGeneration &+= 1
        let currentGen = syncGeneration

        let targetScope = scope ?? targetStore?.remindersScope ?? .allIncomplete
        let items = await fetchReminders(scope: targetScope)

        guard currentGen == self.syncGeneration else { return }

        if let targetStore = targetStore {
            targetStore.remindersScope = targetScope
            targetStore.isUsingRealReminders = true
            // A task EventKit has never seen is not a deleted one: tasks
            // written while access was denied live only here.
            let localOnly = targetStore._todos.filter { $0.id.hasPrefix(TodoItem.localIdPrefix) }
            targetStore._todos = items + localOnly
        }
        lastSyncDate = Date()
        isSyncing = false
    }

    public func addReminder(title: String, into store: PurahWorkspaceStore? = nil) async -> Bool {
        if let store = store {
            self.boundStore = store
        }
        let targetStore = store ?? self.boundStore

        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let status = permissionStatus()
        if status.isGranted {
            if let backend {
                if backend.createReminder(title: trimmed) != nil {
                    await syncReminders(into: targetStore)
                    return true
                }
            } else if let calendar = eventStore.defaultCalendarForNewReminders() {
                let reminder = EKReminder(eventStore: eventStore)
                reminder.title = trimmed
                reminder.calendar = calendar
                do {
                    try eventStore.save(reminder, commit: true)
                    await syncReminders(into: targetStore)
                    return true
                } catch {
                    targetStore?._todos.append(TodoItem(id: TodoItem.localIdPrefix + UUID().uuidString, title: trimmed))
                    return true
                }
            }
        }
        targetStore?._todos.append(TodoItem(id: TodoItem.localIdPrefix + UUID().uuidString, title: trimmed))
        return true
    }

    /// Lists available EventKit Reminders lists (or injected backend lists),
    /// ordering the default Reminders list first.
    public func availableReminderLists() -> [ReminderListInfo] {
        guard permissionStatus().isGranted else { return [] }
        if let backend {
            return backend.availableReminderLists()
        }
        let defaultId = eventStore.defaultCalendarForNewReminders()?.calendarIdentifier
        let items = eventStore.calendars(for: .reminder).map { cal in
            ReminderListInfo(
                id: cal.calendarIdentifier,
                title: cal.title,
                colorHex: SystemCalendarSyncService.hexString(from: cal.cgColor),
                isDefault: cal.calendarIdentifier == defaultId
            )
        }
        return items.sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    /// Synchronously creates a real EventKit reminder (or delegates to the injected test
    /// backend) when authorized, returning the created `TodoItem`. Returns `nil` when
    /// unauthorized, offline, or when saving fails so callers can fall back to local-only.
    public func createSyncedReminder(
        title: String,
        dueDate: Date? = nil,
        listTitle: String? = nil
    ) -> TodoItem? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, permissionStatus().isGranted else { return nil }

        if let backend {
            return backend.createReminder(title: trimmed, dueDate: dueDate, listTitle: listTitle)
        }

        let allLists = eventStore.calendars(for: .reminder)
        let targetCalendar: EKCalendar?
        if let listTitle, !listTitle.isEmpty {
            targetCalendar = allLists.first {
                $0.title.compare(listTitle, options: .caseInsensitive) == .orderedSame
            } ?? eventStore.defaultCalendarForNewReminders() ?? allLists.first
        } else {
            targetCalendar = eventStore.defaultCalendarForNewReminders() ?? allLists.first
        }
        guard let calendar = targetCalendar else {
            return nil
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = trimmed
        reminder.calendar = calendar
        if let dueDate {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: dueDate
            )
        }
        do {
            try eventStore.save(reminder, commit: true)
            let dueTimestamp = dueDate.map { Int($0.timeIntervalSince1970) } ?? 0
            let uniqueId = dueTimestamp > 0 ? "\(reminder.calendarItemIdentifier)_\(dueTimestamp)" : reminder.calendarItemIdentifier
            return TodoItem(
                id: uniqueId,
                title: trimmed,
                listTitle: calendar.title,
                listColorHex: SystemCalendarSyncService.hexString(from: calendar.cgColor),
                dueDate: dueDate,
                isCompleted: false,
                recurrence: nil
            )
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to create reminder: \(error.localizedDescription)"
            )
            return nil
        }
    }

    /// Moves an existing EventKit reminder to another Reminders list.
    /// Returns `false` for local-only items or when permission is unavailable.
    @discardableResult
    public func updateReminderList(id: String, listTitle: String) -> Bool {
        guard !id.hasPrefix(TodoItem.localIdPrefix), permissionStatus().isGranted else {
            return false
        }
        let trimmed = listTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let baseIdentifier = Self.baseIdentifier(from: id)
        if let backend {
            return backend.updateReminderList(baseIdentifier: baseIdentifier, listTitle: trimmed)
        }

        guard let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder,
              let targetCalendar = eventStore.calendars(for: .reminder).first(where: {
                  $0.title.compare(trimmed, options: .caseInsensitive) == .orderedSame
              }) else {
            return false
        }
        item.calendar = targetCalendar
        do {
            try eventStore.save(item, commit: true)
            return true
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to move reminder to list \(trimmed): \(error.localizedDescription)"
            )
            return false
        }
    }

    /// Persists an updated title back to the underlying EventKit reminder.
    ///
    /// Returns `false` for local-only items or when permission is unavailable.
    @discardableResult
    public func updateReminderTitle(id: String, title: String) -> Bool {
        guard !id.hasPrefix(TodoItem.localIdPrefix), permissionStatus().isGranted else {
            return false
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let baseIdentifier = Self.baseIdentifier(from: id)
        if let backend {
            return backend.updateReminderTitle(baseIdentifier: baseIdentifier, title: trimmed)
        }

        guard let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder else {
            return false
        }
        item.title = trimmed
        do {
            try eventStore.save(item, commit: true)
            return true
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to save reminder title: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// Persists an updated due date (or clears it when `nil`) back to the underlying
    /// EventKit reminder. Returns `false` for local-only items or when unauthorized.
    @discardableResult
    public func updateReminderDueDate(id: String, dueDate: Date?) -> Bool {
        guard !id.hasPrefix(TodoItem.localIdPrefix), permissionStatus().isGranted else {
            return false
        }

        let baseIdentifier = Self.baseIdentifier(from: id)
        if let backend {
            return backend.updateReminderDueDate(baseIdentifier: baseIdentifier, dueDate: dueDate)
        }

        guard let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder else {
            return false
        }
        if let dueDate {
            item.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: dueDate
            )
        } else {
            item.dueDateComponents = nil
        }
        do {
            try eventStore.save(item, commit: true)
            return true
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to save reminder due date: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// Deletes the underlying EventKit reminder so future syncs never resurrect it.
    ///
    /// Returns `false` for local-only items or when permission is unavailable.
    @discardableResult
    public func deleteReminder(id: String) -> Bool {
        guard !id.hasPrefix(TodoItem.localIdPrefix), permissionStatus().isGranted else {
            return false
        }

        let baseIdentifier = Self.baseIdentifier(from: id)
        if let backend {
            return backend.deleteReminder(baseIdentifier: baseIdentifier)
        }

        guard let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder else {
            return false
        }
        do {
            try eventStore.remove(item, commit: true)
            return true
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to delete reminder: \(error.localizedDescription)"
            )
            return false
        }
    }

    /// Destinations Save can offer, with the system default list first.
    public func writableContainerTitles() -> [String] {
        guard permissionStatus().isGranted else { return [] }
        let names = eventStore.calendars(for: .reminder).map(\.title).sorted()
        guard let fallback = eventStore.defaultCalendarForNewReminders()?.title, names.contains(fallback) else {
            return names
        }
        return [fallback] + names.filter { $0 != fallback }
    }

    /// Writes one reminder. `TodoPluginState` refreshes itself from
    /// `EKEventStoreChanged`, which `save(commit:)` posts.
    ///
    /// Unlike `addReminder`, a failure is thrown rather than swallowed into a
    /// local-only item: the caller is showing a confirmation card, and telling
    /// the person "saved" about something that went nowhere is the bug this
    /// whole path exists to fix.
    @discardableResult
    public func createReminder(
        title: String,
        dueDate: Date? = nil,
        notes: String? = nil,
        listTitle: String? = nil
    ) throws -> String {
        guard permissionStatus().isGranted else { throw AIActionWriteError.accessDenied }

        let lists = eventStore.calendars(for: .reminder)
        let target: EKCalendar?
        if let listTitle, !listTitle.isEmpty {
            target = lists.first {
                $0.title.compare(listTitle, options: .caseInsensitive) == .orderedSame
            }
            guard target != nil else { throw AIActionWriteError.noWritableContainer(listTitle) }
        } else {
            target = eventStore.defaultCalendarForNewReminders() ?? lists.first
            guard target != nil else { throw AIActionWriteError.noWritableContainer(nil) }
        }

        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = target
        let expectedDue: DateComponents?
        if let dueDate {
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: dueDate
            )
            reminder.dueDateComponents = components
            expectedDue = components
        } else {
            expectedDue = nil
        }

        do {
            try eventStore.save(reminder, commit: true)
        } catch {
            throw AIActionWriteError.saveFailed(error.localizedDescription)
        }

        let identifier = reminder.calendarItemIdentifier
        guard AIActionWriteVerification.hasIdentifier(identifier),
              let fetched = eventStore.calendarItem(withIdentifier: identifier) as? EKReminder,
              AIActionWriteVerification.matchesReminder(
                  expectedTitle: title,
                  expectedDue: expectedDue,
                  fetchedTitle: fetched.title,
                  fetchedDue: fetched.dueDateComponents
              ) else {
            throw AIActionWriteError.unconfirmed(AIActionWriteVerification.reminderUnconfirmedMessage)
        }
        return identifier
    }

    /// Toggles completion in the real Reminders store.
    ///
    /// Returns whether a real reminder was updated. That answer matters to the
    /// caller: Reminders maintains the recurrence itself, so completing a
    /// repeating reminder there already produced the next occurrence. Only a
    /// local-only item needs the pod to derive one.
    @discardableResult
    public func toggleCompletion(id: String, into store: PurahWorkspaceStore? = nil) async -> Bool {
        if let store = store {
            self.boundStore = store
        }
        let targetStore = store ?? self.boundStore

        let status = permissionStatus()
        if status.isGranted, !id.hasPrefix(TodoItem.localIdPrefix) {
            let baseIdentifier = Self.baseIdentifier(from: id)
            if let backend {
                if backend.toggleReminderCompletion(baseIdentifier: baseIdentifier) {
                    await syncReminders(into: targetStore)
                    return true
                }
            } else if let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder {
                item.isCompleted.toggle()
                do {
                    try eventStore.save(item, commit: true)
                    await syncReminders(into: targetStore)
                    return true
                } catch {
                    DiagnosticLogger.shared.error("Reminders", "Failed to save reminder completion: \(error.localizedDescription)")
                }
            }
        }

        if let idx = targetStore?._todos.firstIndex(where: { $0.id == id }) {
            targetStore?._todos[idx].isCompleted.toggle()
        }
        return false
    }

    // MARK: - Recurrence mapping

    /// Reads the repeat schedule EventKit holds for a reminder.
    ///
    /// The pod used to ignore `recurrenceRules` entirely on the theory that the
    /// rule could not round-trip. It can, in this direction at least: a reminder
    /// made repeating in the Reminders app must not show up here as a one-off,
    /// or the rule is invisible exactly where the user looks for it.
    ///
    /// Only the first rule is read. EventKit stores a list so that "every
    /// Monday and Thursday" can be one entry, and the pod's model has no way to
    /// express a union of cadences; taking the first is honest about what the
    /// UI can show.
    static func recurrence(from rules: [EKRecurrenceRule]?) -> TodoRecurrence? {
        guard let rule = rules?.first else { return nil }

        // `.weekdays` is EventKit's "weekly, on Mon–Fri". Detecting it matters
        // because it is the one cadence whose EventKit spelling does not say
        // what it means.
        if rule.frequency == .weekly,
           let days = rule.daysOfTheWeek,
           days.count == 5,
           Set(days.map(\.dayOfTheWeek)) == [.monday, .tuesday, .wednesday, .thursday, .friday] {
            return TodoRecurrence(frequency: .weekdays)
        }

        let frequency: RecurrenceFrequency
        switch rule.frequency {
        case .daily: frequency = .daily
        case .weekly: frequency = .weekly
        case .monthly: frequency = .monthly
        case .yearly: frequency = .yearly
        default: return nil
        }
        return TodoRecurrence(
            frequency: frequency,
            interval: rule.interval,
            endDate: rule.recurrenceEnd?.endDate
        )
    }

    /// The EventKit rule for a pod recurrence.
    ///
    /// The two models are close enough to be lossless in this direction, which
    /// is what makes "set it here, it shows up in Reminders" true.
    static func recurrenceRule(from recurrence: TodoRecurrence) -> EKRecurrenceRule {
        let end: EKRecurrenceEnd? = recurrence.endDate.map { EKRecurrenceEnd(end: $0) }
        switch recurrence.frequency {
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: recurrence.interval, end: end)
        case .weekdays:
            let weekdays: [EKWeekday] = [.monday, .tuesday, .wednesday, .thursday, .friday]
            return EKRecurrenceRule(
                recurrenceWith: .weekly,
                interval: 1,
                daysOfTheWeek: weekdays.map { EKRecurrenceDayOfWeek(dayOfTheWeek: $0, weekNumber: 0) },
                daysOfTheMonth: nil,
                monthsOfTheYear: nil,
                weeksOfTheYear: nil,
                daysOfTheYear: nil,
                setPositions: nil,
                end: end
            )
        case .weekly:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: recurrence.interval, end: end)
        case .monthly:
            return EKRecurrenceRule(recurrenceWith: .monthly, interval: recurrence.interval, end: end)
        case .yearly:
            return EKRecurrenceRule(recurrenceWith: .yearly, interval: recurrence.interval, end: end)
        }
    }

    /// Writes a repeat schedule to the underlying reminder, or clears it.
    ///
    /// Returns false when there is no real reminder behind the id (the item is
    /// local-only), so the caller knows to keep the rule in its own model.
    @discardableResult
    public func setRecurrence(id: String, recurrence: TodoRecurrence?) -> Bool {
        guard !id.hasPrefix(TodoItem.localIdPrefix), permissionStatus().isGranted else { return false }
        let baseIdentifier = Self.baseIdentifier(from: id)
        if let backend {
            return backend.setReminderRecurrence(baseIdentifier: baseIdentifier, recurrence: recurrence)
        }
        guard let item = eventStore.calendarItem(withIdentifier: baseIdentifier) as? EKReminder else {
            return false
        }
        item.recurrenceRules = recurrence.map { [Self.recurrenceRule(from: $0)] }
        do {
            try eventStore.save(item, commit: true)
            return true
        } catch {
            DiagnosticLogger.shared.error(
                "Reminders",
                "Failed to save recurrence: \(error.localizedDescription)"
            )
            return false
        }
    }
}
