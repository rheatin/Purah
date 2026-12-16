// Tests/PurahCoreTests/Phase6NotesCalendarTodosTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@MainActor
private final class MockCalendarBackend: CalendarWriteBackend {
    var calendars: [CalendarSourceInfo]
    var eventsById: [String: CalendarEventItem] = [:]
    var createdCount = 0
    var updatedIdentifiers: [String] = []
    var deletedIdentifiers: [String] = []

    init(calendars: [CalendarSourceInfo]) {
        self.calendars = calendars
    }

    func availableCalendars() -> [CalendarSourceInfo] {
        calendars
    }

    func fetchEvents(in interval: DateInterval) -> [CalendarEventItem] {
        eventsById.values.sorted { $0.startTime < $1.startTime }
    }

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
        let targetCal = resolveWritableCalendar(identifier: calendarIdentifier, title: calendarTitle)
        guard let targetCal else {
            throw AIActionWriteError.noWritableContainer(calendarTitle ?? calendarIdentifier)
        }
        createdCount += 1
        let id = "mock-event-\(createdCount)"
        eventsById[id] = CalendarEventItem(
            id: "\(id)_\(Int(start.timeIntervalSince1970))",
            title: title,
            location: location ?? "Apple Calendar",
            calendarTitle: targetCal.title,
            calendarIdentifier: targetCal.id,
            eventIdentifier: id,
            colorHex: targetCal.colorHex,
            notes: notes,
            startTime: start,
            endTime: end,
            isAllDay: allDay
        )
        return id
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
        guard var existing = eventsById[identifier] else {
            throw AIActionWriteError.saveFailed("Not found")
        }
        existing.title = title
        existing.startTime = start
        existing.endTime = end
        existing.isAllDay = allDay
        existing.location = location ?? "Apple Calendar"
        existing.notes = notes
        if let targetCal = resolveWritableCalendar(identifier: calendarIdentifier, title: calendarTitle) {
            existing.calendarTitle = targetCal.title
            existing.calendarIdentifier = targetCal.id
            existing.colorHex = targetCal.colorHex
        }
        eventsById[identifier] = existing
        updatedIdentifiers.append(identifier)
    }

    func deleteEvent(identifier: String) throws {
        guard eventsById.removeValue(forKey: identifier) != nil else {
            throw AIActionWriteError.saveFailed("Not found")
        }
        deletedIdentifiers.append(identifier)
    }

    private func resolveWritableCalendar(identifier: String?, title: String?) -> CalendarSourceInfo? {
        let writable = calendars.filter(\.allowsContentModifications)
        if let identifier, !identifier.isEmpty {
            return writable.first { $0.id == identifier }
        }
        if let title, !title.isEmpty {
            return writable.first { $0.title.compare(title, options: .caseInsensitive) == .orderedSame }
        }
        return writable.first(where: \.isDefault) ?? writable.first
    }
}

@MainActor
private final class MockRemindersListBackend: RemindersWriteBackend {
    var lists: [ReminderListInfo]
    var items: [TodoItem] = []
    var updatedLists: [(id: String, listTitle: String)] = []
    var updatedDueDates: [(id: String, dueDate: Date?)] = []

    init(lists: [ReminderListInfo]) {
        self.lists = lists
    }

    func availableReminderLists() -> [ReminderListInfo] {
        lists
    }

    func fetchReminders(scope: RemindersScope) async -> [TodoItem] {
        items
    }

    func createReminder(title: String, dueDate: Date?, listTitle: String?) -> TodoItem? {
        let chosen = lists.first { list in
            guard let listTitle else { return list.isDefault }
            return list.title.compare(listTitle, options: .caseInsensitive) == .orderedSame
        } ?? lists.first
        let item = TodoItem(
            id: "ek-rem-\(items.count + 1)",
            title: title,
            listTitle: chosen?.title ?? "Reminders",
            listColorHex: chosen?.colorHex,
            dueDate: dueDate,
            isCompleted: false
        )
        items.append(item)
        return item
    }

    func updateReminderDueDate(baseIdentifier: String, dueDate: Date?) -> Bool {
        updatedDueDates.append((baseIdentifier, dueDate))
        if let idx = items.firstIndex(where: { SystemRemindersSyncService.baseIdentifier(from: $0.id) == baseIdentifier }) {
            items[idx].dueDate = dueDate
        }
        return true
    }

    func updateReminderList(baseIdentifier: String, listTitle: String) -> Bool {
        updatedLists.append((baseIdentifier, listTitle))
        if let idx = items.firstIndex(where: { SystemRemindersSyncService.baseIdentifier(from: $0.id) == baseIdentifier }) {
            items[idx].listTitle = listTitle
            items[idx].listColorHex = lists.first(where: { $0.title == listTitle })?.colorHex
        }
        return true
    }
}

@Suite("Phase 6.2 Notes, Writable Calendar & Todos Tests", .serialized)
@MainActor
struct Phase6NotesCalendarTodosTests {

    // MARK: - 1. Notes: CJK Word Count & 48-Char Auto-Title

    @Test("NoteText.wordCount accurately counts CJK ideographs, kana, and Latin/numeric tokens")
    func testCJKAwareWordCount() {
        #expect(NoteText.wordCount(in: "") == 0)
        #expect(NoteText.wordCount(in: "   \n\t  ") == 0)
        #expect(NoteText.wordCount(in: "你好世界") == 4)
        #expect(NoteText.wordCount(in: "Hello 世界 2026") == 4)
        #expect(NoteText.wordCount(in: "中文，测试！Purah Phase 6.2") == 7)
        #expect(NoteText.wordCount(in: "don't break edge-rail") == 3)
        #expect(NoteText.wordCount(in: "東京タワー 123") == 6)
        #expect(NoteText.wordCount(in: "# Heading\n- [ ] Task one") == 3)
    }

    @Test("NoteDocument.deriveTitle caps cleanly at 48 chars and skips YAML frontmatter")
    func testAutoTitle48CharsAndFrontmatter() {
        let fortyEight = "123456789012345678901234567890123456789012345678"
        let fiftyFive = fortyEight + "9012345"
        let derived = NoteDocument.deriveTitle(from: "# \(fiftyFive)\nbody")
        #expect(derived == fortyEight)
        #expect(derived.count == 48)

        let obsidianDoc = """
        ---
        title: Ignored YAML
        tags: [work, architecture]
        ---

        # Phase 6.2 External Markdown Vault Specification
        Details follow.
        """
        let derivedFromObsidian = NoteDocument.deriveTitle(from: obsidianDoc)
        #expect(derivedFromObsidian == "Phase 6.2 External Markdown Vault Specification")
        #expect(derivedFromObsidian.count == 47)
    }

    // MARK: - 2. Notes: Non-Destructive External Markdown Folder + Watcher

    @Test("External folder mount scans recursively, preserves filenames & unmanaged files, and supports two-way edits")
    func testExternalMarkdownFolderNonDestructiveLifecycle() throws {
        let suite = TestDefaults.uniqueName("phase6_external_notes")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let builtInRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_builtin_notes_\(UUID().uuidString)", isDirectory: true)
        let vaultRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_obsidian_vault_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: builtInRoot)
            try? FileManager.default.removeItem(at: vaultRoot)
        }

        try FileManager.default.createDirectory(at: vaultRoot.appendingPathComponent("Projects/Alpha"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: vaultRoot.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        let rootNoteURL = vaultRoot.appendingPathComponent("Inbox.md")
        let nestedNoteURL = vaultRoot.appendingPathComponent("Projects/Alpha/roadmap-2026.md")
        let unmanagedAssetURL = vaultRoot.appendingPathComponent("Projects/Alpha/diagram.png")
        let hiddenVaultFileURL = vaultRoot.appendingPathComponent(".obsidian/workspace.md")

        let originalFrontmatter = """
        ---
        aliases: [Roadmap]
        ---
        # Alpha Roadmap
        - [ ] Ship external vault
        """
        try "# Daily Inbox\nCapture thoughts".write(to: rootNoteURL, atomically: true, encoding: .utf8)
        try originalFrontmatter.write(to: nestedNoteURL, atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: unmanagedAssetURL)
        try "# Internal Obsidian Metadata".write(to: hiddenVaultFileURL, atomically: true, encoding: .utf8)

        let storage = ScopedPluginStorage(pluginId: "notes-ext", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "notes-ext", customBaseDirectory: builtInRoot)
        let state = NotesPluginState(storage: storage, fileStorage: fileStorage)

        #expect(state.mountExternalFolder(vaultRoot))
        #expect(state.isUsingExternalFolder)
        #expect(state.documents.count == 2)

        // Root file gets root tag; nested file gets relative subdirectory path as tag; hidden .obsidian ignored
        let rootDoc = try #require(state.documents.first { $0.externalRelativePath == "Inbox.md" })
        let nestedDoc = try #require(state.documents.first { $0.externalRelativePath == "Projects/Alpha/roadmap-2026.md" })
        #expect(rootDoc.tag == NotesPluginState.externalRootTag)
        #expect(nestedDoc.tag == "Projects/Alpha")
        #expect(nestedDoc.title == "Alpha Roadmap")

        // Editing a note in Purah preserves its original filename & frontmatter and never sweeps other files
        let editedNested = originalFrontmatter + "\n- [x] Verify non-destructive save"
        state.updateNoteContent(id: nestedDoc.id, content: editedNested)
        state.saveToDisk()

        #expect(FileManager.default.fileExists(atPath: nestedNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: rootNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: unmanagedAssetURL.path))
        #expect(FileManager.default.fileExists(atPath: hiddenVaultFileURL.path))
        #expect(try String(contentsOf: nestedNoteURL, encoding: .utf8) == editedNested)

        // An unmanaged .md file created externally AFTER mount must NEVER be deleted by Purah saveToDisk()
        let externalCreatedURL = vaultRoot.appendingPathComponent("CreatedByObsidian.md")
        try "# Created in Obsidian\nDo not delete".write(to: externalCreatedURL, atomically: true, encoding: .utf8)
        state.saveToDisk()
        #expect(FileManager.default.fileExists(atPath: externalCreatedURL.path))

        // Bulk clearNonFavoriteNotes is safely a no-op in external folder mode
        state.clearNonFavoriteNotes()
        #expect(FileManager.default.fileExists(atPath: rootNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: nestedNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: externalCreatedURL.path))

        // Reloading picks up the externally created file
        state.reloadExternalFolder()
        #expect(state.documents.contains { $0.externalRelativePath == "CreatedByObsidian.md" })

        // Explicit deletion removes ONLY the deleted file and leaves all others untouched
        let createdDoc = try #require(state.documents.first { $0.externalRelativePath == "CreatedByObsidian.md" })
        state.deleteNote(id: createdDoc.id)
        #expect(!FileManager.default.fileExists(atPath: externalCreatedURL.path))
        #expect(FileManager.default.fileExists(atPath: rootNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: nestedNoteURL.path))

        // Persistence across relaunch restores the mounted external folder automatically
        let relaunched = NotesPluginState(storage: storage, fileStorage: fileStorage)
        #expect(relaunched.isUsingExternalFolder)
        #expect(relaunched.documents.contains { $0.externalRelativePath == "Projects/Alpha/roadmap-2026.md" })

        // Switching back to Built-in Storage tears down external mode without touching external vault files
        relaunched.useBuiltInStorage()
        #expect(!relaunched.isUsingExternalFolder)
        #expect(FileManager.default.fileExists(atPath: rootNoteURL.path))
        #expect(FileManager.default.fileExists(atPath: nestedNoteURL.path))
    }

    @Test("External folder watcher automatically reloads edits made outside Purah")
    func testExternalFolderWatcherReloadsExternalEdits() async throws {
        let suite = TestDefaults.uniqueName("phase6_external_watcher")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let builtInRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_builtin_watch_\(UUID().uuidString)", isDirectory: true)
        let vaultRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_vault_watch_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: builtInRoot)
            try? FileManager.default.removeItem(at: vaultRoot)
        }

        try FileManager.default.createDirectory(at: vaultRoot, withIntermediateDirectories: true)
        let noteURL = vaultRoot.appendingPathComponent("live.md")
        try "# Initial Title\nVersion 1".write(to: noteURL, atomically: true, encoding: .utf8)

        let state = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes-watch", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes-watch", customBaseDirectory: builtInRoot)
        )
        state.externalReloadDebounce = .milliseconds(40)
        #expect(state.mountExternalFolder(vaultRoot))
        #expect(state.documents.first?.content.contains("Version 1") == true)

        // Simulate an external editor (Obsidian / Finder) atomically writing a new version
        try "# Updated Externally\nVersion 2 from Obsidian".write(to: noteURL, atomically: true, encoding: .utf8)

        // Wait briefly for DispatchSourceFileSystemObject + 40ms debounce
        for _ in 0..<25 {
            if state.documents.first?.content.contains("Version 2 from Obsidian") == true {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        #expect(state.documents.first?.content.contains("Version 2 from Obsidian") == true)
        #expect(state.documents.first?.title == "Updated Externally")

        // Clean teardown on unmount
        state.useBuiltInStorage()
    }

    // MARK: - 3. Writable Calendar & Per-Calendar Visibility Filters

    @Test("SystemCalendarSyncService & CalendarPluginState support create, update, delete, and persisted visibility filters")
    func testWritableCalendarCRUDAndVisibilityFilter() throws {
        let suite = TestDefaults.uniqueName("phase6_calendar_crud")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let workCal = CalendarSourceInfo(id: "cal-work", title: "Work", colorHex: "#0A84FF", allowsContentModifications: true, isSubscribed: false, isDefault: true)
        let holidayCal = CalendarSourceInfo(id: "cal-holidays", title: "US Holidays", colorHex: "#30D158", allowsContentModifications: false, isSubscribed: true, isDefault: false)
        let personalCal = CalendarSourceInfo(id: "cal-personal", title: "Personal", colorHex: "#FF9F0A", allowsContentModifications: true, isSubscribed: false, isDefault: false)

        let backend = MockCalendarBackend(calendars: [workCal, holidayCal, personalCal])
        let service = SystemCalendarSyncService(permissionStatus: { .authorized }, backend: backend)

        #expect(service.availableCalendars().count == 3)
        #expect(service.writableContainerTitles() == ["Work", "Personal"])

        let storage = ScopedPluginStorage(pluginId: "cal-phase6", defaults: defaults)
        let state = CalendarPluginState(
            storage: storage,
            calendarService: service,
            permissionStatus: { .authorized },
            eventFetcher: { _ in [] }
        )
        state.events = []

        // 1. Create events across two calendars
        let start = Date().addingTimeInterval(3600)
        let end = start.addingTimeInterval(3600)
        let createdWork = try state.createEvent(
            title: "Design Critique",
            start: start,
            end: end,
            location: "Studio A",
            notes: "Bring prototypes",
            calendarIdentifier: workCal.id,
            calendarTitle: workCal.title,
            store: store
        )
        #expect(backend.createdCount == 1)
        #expect(createdWork.calendarIdentifier == "cal-work")
        #expect(state.events.contains { $0.id == createdWork.id })
        #expect(store._calendarEvents.contains { $0.id == createdWork.id })

        // Add a holiday event to test visibility filtering
        let holidayEvent = CalendarEventItem(
            id: "holiday-1",
            title: "National Holiday",
            calendarTitle: holidayCal.title,
            calendarIdentifier: holidayCal.id,
            eventIdentifier: "holiday-1",
            colorHex: holidayCal.colorHex,
            startTime: start,
            endTime: end,
            isAllDay: true
        )
        backend.eventsById["holiday-1"] = holidayEvent
        state.events.append(holidayEvent)
        state.save()

        // 2. Edit the created event
        let newStart = start.addingTimeInterval(1800)
        let newEnd = newStart.addingTimeInterval(5400)
        try state.updateEvent(
            createdWork,
            title: "Design Critique (Extended)",
            start: newStart,
            end: newEnd,
            allDay: false,
            location: "Studio B",
            notes: "Updated agenda",
            calendarIdentifier: personalCal.id,
            calendarTitle: personalCal.title,
            store: store
        )
        #expect(backend.updatedIdentifiers == ["mock-event-1"])
        let updated = try #require(state.events.first { $0.id == createdWork.id })
        #expect(updated.title == "Design Critique (Extended)")
        #expect(updated.calendarIdentifier == personalCal.id)
        #expect(updated.location == "Studio B")

        // 3. Per-calendar visibility filter hides noisy calendars & persists across relaunch
        state.setCalendarHidden(true, identifier: holidayCal.id, store: store)
        #expect(state.isCalendarHidden(holidayCal.id))
        #expect(!state.events.contains { $0.calendarIdentifier == holidayCal.id })
        #expect(state.events.contains { $0.id == createdWork.id })
        #expect(!store._calendarEvents.contains { $0.calendarIdentifier == holidayCal.id })

        let reloaded = CalendarPluginState(
            storage: storage,
            calendarService: service,
            permissionStatus: { .authorized }
        )
        #expect(reloaded.hiddenCalendarIdentifiers.contains(holidayCal.id))
        #expect(!reloaded.visibleEvents.contains { $0.calendarIdentifier == holidayCal.id })

        // Show all restores visibility
        state.showAllCalendars(store: store)
        #expect(state.hiddenCalendarIdentifiers.isEmpty)

        // 4. Delete the event
        try state.deleteEvent(updated, store: store)
        #expect(backend.deletedIdentifiers == ["mock-event-1"])
        #expect(!state.events.contains { $0.id == createdWork.id })
        #expect(!store._calendarEvents.contains { $0.id == createdWork.id })
    }

    // MARK: - 4. Todos: Search Filter, Custom Due Date & Reminders List Picker

    @Test("TodoPluginState supports search filtering, custom due date write-back, and Reminders list selection")
    func testTodoSearchCustomDueDateAndListPicker() throws {
        let suite = TestDefaults.uniqueName("phase6_todos_polish")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let inboxList = ReminderListInfo(id: "list-inbox", title: "Reminders", colorHex: "#30D158", isDefault: true)
        let workList = ReminderListInfo(id: "list-work", title: "Work", colorHex: "#0A84FF", isDefault: false)
        let errandsList = ReminderListInfo(id: "list-errands", title: "Errands", colorHex: "#FF9F0A", isDefault: false)

        let backend = MockRemindersListBackend(lists: [inboxList, workList, errandsList])
        let service = SystemRemindersSyncService(permissionStatus: { .authorized }, backend: backend)
        let storage = ScopedPluginStorage(pluginId: "todo-phase6", defaults: defaults)
        let state = TodoPluginState(storage: storage, remindersService: service)
        state.todos = []

        #expect(state.availableLists.map(\.title) == ["Reminders", "Work", "Errands"])

        // 1. Add task with custom due date and explicit Reminders list
        let customDue = Date(timeIntervalSince1970: 1_800_000_000)
        state.addTodo(
            title: "Ship Phase 6.2 release notes",
            dueDate: customDue,
            listTitle: "Work",
            persistToReminders: true,
            store: store
        )
        state.addTodo(
            title: "Buy espresso beans",
            dueDate: nil,
            listTitle: "Errands",
            persistToReminders: true,
            store: store
        )

        #expect(state.todos.count == 2)
        let workTask = try #require(state.todos.first { $0.title == "Ship Phase 6.2 release notes" })
        #expect(workTask.listTitle == "Work")
        #expect(workTask.dueDate == customDue)

        // 2. Search filter matches by title and by list name (case-insensitive)
        state.searchQuery = "espresso"
        #expect(state.filteredTodos().map(\.title) == ["Buy espresso beans"])

        state.searchQuery = "WORK"
        #expect(state.filteredTodos().map(\.title) == ["Ship Phase 6.2 release notes"])

        state.searchQuery = "nonexistent-term"
        #expect(state.filteredTodos().isEmpty)

        state.searchQuery = ""
        #expect(state.filteredTodos().count == 2)

        // 3. Move task to another Reminders list & update custom due date
        let updatedDue = customDue.addingTimeInterval(7200)
        state.setDueDate(id: workTask.id, date: updatedDue)
        state.setList(id: workTask.id, listTitle: "Errands", store: store)

        let moved = try #require(state.todos.first { $0.id == workTask.id })
        #expect(moved.listTitle == "Errands")
        #expect(moved.dueDate == updatedDue)
        #expect(backend.updatedLists.last?.listTitle == "Errands")
        #expect(backend.updatedDueDates.last?.dueDate == updatedDue)
    }

    @Test("TodoPlugin exposes Add & Filter in Host Drawer Header and tracks active/focus state")
    func testTodoPluginHeaderTrailingControlsAndFocusTriggers() {
        let suite = TestDefaults.uniqueName("todo_header_controls")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let storage = ScopedPluginStorage(pluginId: "todo-header-test", defaults: defaults)
        let state = TodoPluginState(storage: storage)
        let plugin = TodoPlugin(state: state)
        let pod = SlotPod(
            id: "todo",
            name: "Todos",
            systemIcon: "checklist",
            edge: .right,
            range: NormalizedRange(start: 0.0, length: 0.25),
            ambientStyle: .ghostDot,
            preferredZone: .goldenAction,
            ergonomicWeight: 40.0
        )
        let ctx = PurahPluginContext(
            pod: pod,
            edge: .right,
            railWidth: 8,
            slotHeight: 250,
            drawerWidth: 340,
            isExpanded: true,
            isPinned: false,
            accentColor: .green,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )

        // Default resting state: neither composer nor filter expanded
        #expect(!state.isQuickAddExpanded)
        #expect(!state.isFilterExpanded)
        let initialItems = plugin.headerTrailingItems(context: ctx)
        #expect(initialItems.map(\.id) == ["toggleAdd", "toggleFilter", "open", "completed"])
        #expect(initialItems[0].isActive == false)
        #expect(initialItems[1].isActive == false)
        #expect(initialItems[2].isActive == true)
        #expect(initialItems[3].isActive == false)

        // Toggle Add expands composer and increments focus trigger
        plugin.onHeaderAction(actionId: "toggleAdd", context: ctx)
        #expect(state.isQuickAddExpanded)
        #expect(state.quickAddFocusTrigger == 1)
        #expect(plugin.headerTrailingItems(context: ctx)[0].isActive == true)

        // Toggle Filter expands filter bar and increments focus trigger
        plugin.onHeaderAction(actionId: "toggleFilter", context: ctx)
        #expect(state.isFilterExpanded)
        #expect(state.filterFocusTrigger == 1)
        #expect(plugin.headerTrailingItems(context: ctx)[1].isActive == true)

        // Collapsing Filter while searchQuery is non-empty keeps header filter icon active
        state.searchQuery = "urgent"
        plugin.onHeaderAction(actionId: "toggleFilter", context: ctx)
        #expect(!state.isFilterExpanded)
        #expect(plugin.headerTrailingItems(context: ctx)[1].isActive == true)

        // Clearing searchQuery removes the active highlight when collapsed
        state.searchQuery = ""
        #expect(plugin.headerTrailingItems(context: ctx)[1].isActive == false)
    }

    @Test("Calendar and Todo views use PurahThemedToggle & PurahThemedDateTimePicker instead of raw AppKit controls")
    func testCalendarAndTodoUseThemedControls() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let calendarDrawer = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/CalendarDrawerView.swift"),
            encoding: .utf8
        )
        let calendarPlugin = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PurahUI/Plugins/BuiltIn/CalendarPlugin.swift"),
            encoding: .utf8
        )
        let todoDrawer = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/PurahUI/DrawerPanels/TodoDrawerView.swift"),
            encoding: .utf8
        )

        #expect(!calendarDrawer.contains("DatePicker("))
        #expect(!calendarDrawer.contains(".toggleStyle(.switch)"))
        #expect(calendarDrawer.contains("PurahThemedDateTimePicker("))
        #expect(calendarDrawer.contains("PurahThemedToggle("))

        #expect(!calendarPlugin.contains(".buttonStyle(.borderedProminent)"))
        #expect(!calendarPlugin.contains(".toggleStyle(.switch)"))
        #expect(calendarPlugin.contains("PurahThemedToggle("))

        #expect(!todoDrawer.contains("DatePicker("))
        #expect(todoDrawer.contains("PurahThemedDateTimePicker("))
    }
}
