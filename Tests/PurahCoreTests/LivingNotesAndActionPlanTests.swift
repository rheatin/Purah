// Tests/PurahCoreTests/LivingNotesAndActionPlanTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Wave 4: Living Notes, Word Diff, Action Plans & Active-App Writeback", .serialized)
@MainActor
struct LivingNotesAndActionPlanTests {

    // MARK: - Isolated Test Helpers

    private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        private var map: [String: String] = [:]
        func secret(forKey key: String) -> String? { lock.withLock { map[key] } }
        func setSecret(_ value: String?, forKey key: String) {
            lock.withLock {
                if let value, !value.isEmpty { map[key] = value } else { map.removeValue(forKey: key) }
            }
        }
    }

    private final class LockedBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T
        init(_ value: T) { self.value = value }
        func get() -> T { lock.withLock { value } }
        func set(_ newValue: T) { lock.withLock { value = newValue } }
    }

    @MainActor
    private final class MockCalendarBackend: CalendarWriteBackend {
        var calendars: [CalendarSourceInfo] = [
            CalendarSourceInfo(id: "cal-work", title: "Work", colorHex: "#0A84FF", allowsContentModifications: true, isDefault: true)
        ]
        var events: [CalendarEventItem] = []
        var updatedRecords: [(id: String, title: String, start: Date, end: Date)] = []

        func availableCalendars() -> [CalendarSourceInfo] { calendars }
        func fetchEvents(in interval: DateInterval) -> [CalendarEventItem] { events }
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
            let id = "evt-\(UUID().uuidString)"
            events.append(CalendarEventItem(
                id: id,
                title: title,
                calendarTitle: calendarTitle ?? "Work",
                eventIdentifier: id,
                notes: notes,
                startTime: start,
                endTime: end,
                isAllDay: allDay
            ))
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
            updatedRecords.append((identifier, title, start, end))
            if let idx = events.firstIndex(where: {
                $0.eventIdentifier == identifier || SystemCalendarSyncService.baseIdentifier(from: $0.id) == identifier
            }) {
                events[idx].title = title
                events[idx].startTime = start
                events[idx].endTime = end
            }
        }
    }

    @MainActor
    private final class MockRemindersBackend: RemindersWriteBackend {
        var lists: [ReminderListInfo] = [
            ReminderListInfo(id: "list-work", title: "Work", colorHex: "#30D158", isDefault: true)
        ]
        var todos: [TodoItem] = []
        var updatedDueDates: [(baseId: String, dueDate: Date?)] = []

        func fetchReminders(scope: RemindersScope) async -> [TodoItem] { todos }
        func availableReminderLists() -> [ReminderListInfo] { lists }
        func createReminder(title: String) -> TodoItem? {
            createReminder(title: title, dueDate: nil, listTitle: nil)
        }
        func createReminder(title: String, dueDate: Date?, listTitle: String?) -> TodoItem? {
            let item = TodoItem(
                id: "rem-\(UUID().uuidString)",
                title: title,
                listTitle: listTitle ?? "Work",
                dueDate: dueDate,
                isCompleted: false
            )
            todos.append(item)
            return item
        }
        func updateReminderDueDate(baseIdentifier: String, dueDate: Date?) -> Bool {
            updatedDueDates.append((baseIdentifier, dueDate))
            if let idx = todos.firstIndex(where: {
                SystemRemindersSyncService.baseIdentifier(from: $0.id) == baseIdentifier
            }) {
                todos[idx].dueDate = dueDate
                return true
            }
            return false
        }
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeIsolatedState(
        defaults: UserDefaults,
        tempDir: URL,
        bridge: PurahPluginAIBridge = PurahPluginAIBridge(),
        transport: AIAssistantService.StreamTransport? = nil
    ) -> AIAssistantPluginState {
        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_wave4_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_wave4_test", customBaseDirectory: tempDir)
        )
        let service = AIAssistantService(transport: transport ?? { _, _, _, _ in "ok" })
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: service,
            pluginAIBridge: bridge
        )
        state.isLongTermMemoryEnabled = false
        return state
    }

    // MARK: - 1. Parser & Backward-Compatible Model Tests

    @Test("AIActionDraftParser parses note_update and mixed multi-step purah-action arrays")
    func testNoteUpdateAndMultiStepParser() throws {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let answer = """
        I've prepared a 3-step rollout plan and updated your pinned spec note.

        ```purah-action
        [
          {
            "kind": "note_update",
            "targetId": "note-spec-1",
            "title": "Wave 4 Rollout Spec",
            "notes": "# Wave 4 Rollout Spec\\n- Ship Living Notes with word-level diff\\n- Verify 340pt dark drawer"
          },
          {
            "kind": "event",
            "title": "Wave 4 Launch Review",
            "start": "2026-12-24T10:00:00+08:00",
            "end": "2026-12-24T11:00:00+08:00",
            "container": "Work"
          },
          {
            "kind": "task",
            "title": "Publish release notes",
            "start": "2026-12-24T17:00:00+08:00",
            "container": "Work"
          }
        ]
        ```
        """

        let drafts = AIActionDraftParser.extractAll(from: answer, timeZone: tz)
        #expect(drafts.count == 3)
        #expect(drafts[0].kind == .noteUpdate)
        #expect(drafts[0].targetId == "note-spec-1")
        #expect(drafts[0].title == "Wave 4 Rollout Spec")
        #expect(drafts[0].notes?.contains("word-level diff") == true)
        #expect(drafts[1].kind == .event)
        #expect(drafts[1].title == "Wave 4 Launch Review")
        #expect(drafts[2].kind == .task)
        #expect(drafts[2].title == "Publish release notes")

        let stripped = AIActionDraftParser.strippingActionBlock(from: answer)
        #expect(!stripped.contains("purah-action"))
        #expect(stripped.contains("3-step rollout plan"))
    }

    @Test("AIChatSession decodes legacy sessions without pinnedNoteId and round-trips pinnedNoteId")
    func testAIChatSessionPinnedNoteCodableBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "id": "sess-legacy",
          "title": "Legacy Thread",
          "messages": [],
          "isFavorite": false,
          "providerKind": "apple_intelligence",
          "estimatedByteSize": 0,
          "lastConsolidatedMessageCount": 0,
          "messageCount": 0,
          "cachedAnsweredModels": [],
          "cachedAssetPaths": []
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AIChatSession.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.id == "sess-legacy")
        #expect(decodedLegacy.pinnedNoteId == nil)

        var session = decodedLegacy
        session.pinnedNoteId = "living-note-42"
        let encoded = try JSONEncoder().encode(session)
        let reEncoded = try JSONDecoder().decode(AIChatSession.self, from: encoded)
        #expect(reEncoded.pinnedNoteId == "living-note-42")
        #expect(reEncoded.dehydratedMetadataCopy().pinnedNoteId == "living-note-42")
    }

    // MARK: - 2. Living Note Lifecycle, Prompt Injection & Word Diff

    @Test("Living Note pins to session, injects <pinned_living_note> context, and updates in-place with word diff")
    func testLivingNoteLifecycleAndWordDiff() async throws {
        let suite = TestDefaults.uniqueName("wave4_living_note")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave4-living-note")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir.appendingPathComponent("notes"))
        )
        let notesPlugin = QuickNotesPlugin(state: notesState)
        let bridge = PurahPluginAIBridge()
        bridge.register(notesPlugin)

        let capturedMessages = LockedBox<[AIChatMessage]>([])
        let aiState = makeIsolatedState(
            defaults: defaults,
            tempDir: tempDir,
            bridge: bridge,
            transport: { request, _, _, _ in
                capturedMessages.set(request.messages)
                return "Updated the spec."
            }
        )
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let initialBody = "# Launch Checklist\n- Draft migration guide\n- Run beta build"
        let pinnedCandidate = aiState.pinTurnAsLivingNote(
            content: initialBody,
            suggestedTitle: "Launch Checklist",
            store: store
        )
        let pinned = try #require(pinnedCandidate)
        #expect(aiState.activeSession?.pinnedNoteId == pinned.id)
        #expect(aiState.currentPinnedLivingNote()?.id == pinned.id)

        // Manual edit in Quick Notes must be reflected in the next prompt's <pinned_living_note> block
        let manuallyEdited = "# Launch Checklist\n- Draft migration guide\n- Run beta build\n- Confirm signing cert"
        notesState.updateNoteContent(id: pinned.id, content: manuallyEdited)
        notesState.save()

        aiState.sendPrompt("Add canary rollout step", role: AIRolePreset.from(action: .ask), includeHistory: true)
        try await Task.sleep(for: .milliseconds(80))

        let sentPrompt = capturedMessages.get().last(where: { $0.role == .user })?.content ?? ""
        #expect(sentPrompt.contains("<pinned_living_note id=\"\(pinned.id)\" title=\"Launch Checklist\">"))
        #expect(sentPrompt.contains("Confirm signing cert"))
        #expect(sentPrompt.contains("</pinned_living_note>"))

        // Apply note_update via QuickNotesPlugin AI action bridge
        let updatedBody = "# Launch Checklist\n- Draft migration guide\n- Run canary build\n- Confirm signing cert"
        let actionResult = bridge.executeAction(
            podId: "notes",
            actionId: "update_note",
            parameters: ["note_id": pinned.id, "content": updatedBody],
            store: store
        )
        #expect(actionResult.succeeded)
        #expect(notesState.documents.first(where: { $0.id == pinned.id })?.content == updatedBody)

        // Verify AITextDiffEngine.diffWords detects added ("canary") & removed ("beta") tokens
        let diffTokens = AITextDiffEngine.diffWords(original: manuallyEdited, modified: updatedBody)
        #expect(diffTokens.contains(where: { $0.kind == .removed && $0.text.contains("beta") }))
        #expect(diffTokens.contains(where: { $0.kind == .added && $0.text.contains("canary") }))

        // Unbind removes session link cleanly
        aiState.bindSessionToLivingNote(noteId: nil)
        #expect(aiState.activeSession?.pinnedNoteId == nil)
        #expect(aiState.currentPinnedLivingNote() == nil)
    }

    // MARK: - 3. Composite Action Plan Batch Execution & Safety Invariant

    @Test("executeActionPlan executes safe structured steps and skips .shell & destructive plugin actions")
    func testCompositeActionPlanSafetyInvariant() throws {
        let suite = TestDefaults.uniqueName("wave4_action_plan")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave4-action-plan")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir.appendingPathComponent("notes"))
        )
        let notesPlugin = QuickNotesPlugin(state: notesState)
        let bridge = PurahPluginAIBridge()
        bridge.register(notesPlugin)

        let aiState = makeIsolatedState(defaults: defaults, tempDir: tempDir, bridge: bridge)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let toastLog = LockedBox<[String]>([])
        store.onToast = { message, _ in
            toastLog.set(toastLog.get() + [message])
        }

        let seedDoc = notesState.createNote(title: "Sprint Log", content: "# Sprint Log\n- Kickoff done")
        let msgId = UUID()
        let assistantMsg = AIChatMessage(id: msgId, role: .assistant, content: "Plan ready")
        aiState.sessions[0].messages.append(assistantMsg)

        let drafts: [AIActionDraft] = [
            AIActionDraft(kind: .note, title: "Meeting Summary", notes: "# Meeting Summary\n- Shipped Wave 4"),
            AIActionDraft(kind: .clipboard, title: "Copy Release Tag", notes: "v4.0.0-wave4"),
            AIActionDraft(
                kind: .pluginAction,
                title: "Update Sprint Log",
                podId: "notes",
                actionId: "update_note",
                parameters: ["note_id": seedDoc.id, "content": "# Sprint Log\n- Kickoff done\n- Wave 4 merged"]
            ),
            AIActionDraft(kind: .shell, title: "Run Cleanup Script", command: "rm -rf /tmp/nonexistent-purah-test-dir")
        ]

        let scratchPasteboard = NSPasteboard(name: NSPasteboard.Name("purah.test.plan.\(UUID().uuidString)"))
        let batchResult = aiState.executeActionPlan(
            drafts: drafts,
            messageID: msgId,
            store: store,
            pasteboard: scratchPasteboard
        )

        #expect(batchResult.executedCount == 3)
        #expect(batchResult.skippedIndices == [3])
        #expect(batchResult.errors.isEmpty)

        #expect(aiState.isActionDraftSaved(messageId: msgId, index: 0, totalCount: 4))
        #expect(aiState.isActionDraftSaved(messageId: msgId, index: 1, totalCount: 4))
        #expect(aiState.isActionDraftSaved(messageId: msgId, index: 2, totalCount: 4))
        #expect(!aiState.isActionDraftSaved(messageId: msgId, index: 3, totalCount: 4))

        // Side effects verified on isolated stores & scratch pasteboard
        #expect(notesState.documents.contains(where: { $0.title == "Meeting Summary" }))
        #expect(scratchPasteboard.string(forType: .string) == "v4.0.0-wave4")
        #expect(notesState.documents.first(where: { $0.id == seedDoc.id })?.content.contains("Wave 4 merged") == true)
        #expect(!toastLog.get().isEmpty)

        // Destructive command embedded inside a pluginAction is also rejected from batch execution
        let destructivePluginDraft = AIActionDraft(
            kind: .pluginAction,
            title: "Wipe folder",
            podId: "terminal",
            actionId: "run_command",
            parameters: ["command": "rm -rf ~/Desktop"]
        )
        #expect(aiState.isSafeForBatchExecution(destructivePluginDraft) == false)
    }

    // MARK: - 4. Calendar & Todo Reschedule Actions (Mock Backends)

    @Test("calendar.reschedule_event and todo.reschedule_task update events and reminders via isolated mock backends")
    func testCalendarAndTodoRescheduleActions() throws {
        let suite = TestDefaults.uniqueName("wave4_reschedule")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let calBackend = MockCalendarBackend()
        let initialStart = try AIActionDraftParser.parseDate("2026-12-23T14:00:00+08:00")
        let initialEnd = try AIActionDraftParser.parseDate("2026-12-23T15:00:00+08:00")
        let calService = SystemCalendarSyncService(permissionStatus: { .authorized }, backend: calBackend)
        let createdEventId = try calService.createEvent(
            title: "Architecture Review",
            start: initialStart,
            end: initialEnd,
            calendarTitle: "Work"
        )
        let calState = CalendarPluginState(
            storage: ScopedPluginStorage(pluginId: "calendar", defaults: defaults),
            calendarService: calService,
            permissionStatus: { .authorized },
            eventFetcher: { _ in await MainActor.run { calBackend.events } }
        )
        let calPlugin = CalendarPlugin(state: calState)

        let remBackend = MockRemindersBackend()
        let initialDue = try AIActionDraftParser.parseDate("2026-12-23T18:00:00+08:00")
        let createdTodo = try #require(remBackend.createReminder(title: "Submit PR", dueDate: initialDue, listTitle: "Work"))
        let remService = SystemRemindersSyncService(permissionStatus: { .authorized }, backend: remBackend)
        let todoState = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todo", defaults: defaults),
            remindersService: remService
        )
        let todoPlugin = TodoPlugin(state: todoState)

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = calBackend.events
        store._todos = [createdTodo]
        calState.events = calBackend.events
        todoState.todos = [createdTodo]

        let bridge = PurahPluginAIBridge()
        bridge.register(calPlugin)
        bridge.register(todoPlugin)

        let newEventStartISO = "2026-12-24T16:30:00+08:00"
        let calResult = bridge.executeAction(
            podId: "calendar",
            actionId: "reschedule_event",
            parameters: ["event_id": createdEventId, "start": newEventStartISO],
            store: store
        )
        #expect(calResult.succeeded)
        #expect(calBackend.updatedRecords.count == 1)
        let expectedEventStart = try AIActionDraftParser.parseDate(newEventStartISO)
        #expect(calBackend.updatedRecords.first?.start == expectedEventStart)
        #expect(calBackend.updatedRecords.first?.end == expectedEventStart.addingTimeInterval(3600))

        let newTaskDueISO = "2026-12-25T09:00:00+08:00"
        let todoResult = bridge.executeAction(
            podId: "todo",
            actionId: "reschedule_task",
            parameters: ["title": "Submit PR", "due_date": newTaskDueISO],
            store: store
        )
        #expect(todoResult.succeeded)
        #expect(remBackend.updatedDueDates.count == 1)
        let expectedTaskDue = try AIActionDraftParser.parseDate(newTaskDueISO)
        #expect(remBackend.updatedDueDates.first?.dueDate == expectedTaskDue)
        #expect(todoState.todos.first(where: { $0.id == createdTodo.id })?.dueDate == expectedTaskDue)
    }

    // MARK: - 5. Active-App Writeback (Isolated Pasteboard)

    @Test("replaceSelectionInTargetApp writes clean reply text onto isolated pasteboard")
    func testActiveAppWritebackIsolatedPasteboard() {
        let scratch = NSPasteboard(name: NSPasteboard.Name("purah.test.writeback.\(UUID().uuidString)"))
        let service = AIAssistantService(transport: { _, _, _, _ in "" })
        let reply = "Updated architecture summary ready for Xcode."
        service.replaceSelectionInTargetApp(with: reply, pasteboard: scratch)
        #expect(scratch.string(forType: .string) == reply)
    }

    // MARK: - 6. UI Snapshot Tests (340pt Dark & 420pt Light)

    private func renderPNG<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool,
        accentColor: Color,
        to url: URL
    ) throws {
        let appearance = try #require(NSAppearance(named: isDark ? .darkAqua : .aqua))
        let scheme: ColorScheme = isDark ? .dark : .light
        let tokens = PurahSurfaceTokens(colorScheme: scheme)
        let drawerShape = PurahDrawerShape.composite(
            edge: .right,
            radius: CGFloat(tokens.geometry.drawerOuterRadius)
        )
        let rootView = view
            .padding(6)
            .frame(width: size.width, height: size.height)
            .liquidDrawerBackground(shape: drawerShape, accentColor: accentColor)
            .environment(\.colorScheme, scheme)

        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.appearance = appearance

        let previousAppearance = NSApp?.appearance
        NSApp?.appearance = appearance
        defer { NSApp?.appearance = previousAppearance }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.backgroundColor = isDark ? .black : .white
        window.appearance = appearance
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            Issue.record("Failed to allocate bitmapImageRep for \(url.lastPathComponent)")
            return
        }
        appearance.performAsCurrentDrawingAppearance {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
        }
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("Failed to encode PNG for \(url.lastPathComponent)")
            return
        }
        try png.write(to: url, options: .atomic)
        window.orderOut(nil)

        #expect(hosting.bounds.width <= size.width + 0.5)
    }

    @Test("UI Snapshot: Living Note strip, 3-step Action Plan with word diff, and writeback footer at 340pt Dark & 420pt Light")
    func testLivingNoteAndActionPlanUISnapshots() throws {
        let suite = TestDefaults.uniqueName("wave4_ui_snapshots")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave4-snapshots")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: tempDir.appendingPathComponent("notes"))
        )
        let originalMarkdown = "# Wave 4 Spec\n- Ship Living Notes with basic preview\n- Target 380pt drawer width"
        let doc = notesState.createNote(title: "Wave 4 Spec", content: originalMarkdown)

        let notesPlugin = QuickNotesPlugin(state: notesState)
        let bridge = PurahPluginAIBridge()
        bridge.register(notesPlugin)

        let aiState = makeIsolatedState(defaults: defaults, tempDir: tempDir, bridge: bridge)
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let sessionId = aiState.sessions[0].id
        aiState.activeSessionId = sessionId
        aiState.sessions[0].pinnedNoteId = doc.id

        let userTurn = AIChatMessage(
            role: .user,
            content: "Refine the spec for 340pt narrow drawers, schedule launch review, and add a release task."
        )
        let assistantContent = """
        I updated your pinned **Wave 4 Spec** with inline word-level diffing and staged your launch review and task.

        ```purah-action
        [
          {
            "kind": "note_update",
            "targetId": "\(doc.id)",
            "title": "Wave 4 Spec",
            "notes": "# Wave 4 Spec\\n- Ship Living Notes with inline word-level diff\\n- Verify 340pt narrow drawer width"
          },
          {
            "kind": "event",
            "title": "Wave 4 Launch Review",
            "start": "2026-12-24T10:00:00+08:00",
            "end": "2026-12-24T11:00:00+08:00"
          },
          {
            "kind": "task",
            "title": "Tag release candidate v4.0",
            "start": "2026-12-24T17:00:00+08:00"
          }
        ]
        ```
        """
        let assistantTurn = AIChatMessage(
            role: .assistant,
            content: assistantContent,
            resolvedModel: "claude-sonnet-4-5",
            providerKind: .httpAnthropic
        )
        aiState.sessions[0].messages = [userTurn, assistantTurn]

        let askRole = AIRolePreset.from(action: .ask)
        let outDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let darkURL = outDir.appendingPathComponent("wave4_living_note_plan_340_dark.png")
        let wave6DarkURL = outDir.appendingPathComponent("wave6_living_note_plan_340_dark.png")
        let lightURL = outDir.appendingPathComponent("wave4_living_note_plan_420_light.png")

        let darkView = AIAssistantThreadView(
            role: askRole,
            state: aiState,
            store: store,
            cardWidth: 328,
            cardHeight: 498,
            initialComposerExpanded: false
        )
        try renderPNG(
            darkView,
            size: CGSize(width: 340, height: 510),
            isDark: true,
            accentColor: Color(hex: askRole.colorHex),
            to: darkURL
        )
        try renderPNG(
            darkView,
            size: CGSize(width: 340, height: 510),
            isDark: true,
            accentColor: Color(hex: askRole.colorHex),
            to: wave6DarkURL
        )

        let lightView = AIAssistantThreadView(
            role: askRole,
            state: aiState,
            store: store,
            cardWidth: 408,
            cardHeight: 498,
            initialComposerExpanded: false
        )
        try renderPNG(
            lightView,
            size: CGSize(width: 420, height: 510),
            isDark: false,
            accentColor: Color(hex: askRole.colorHex),
            to: lightURL
        )

        #expect(FileManager.default.fileExists(atPath: darkURL.path))
        #expect(FileManager.default.fileExists(atPath: wave6DarkURL.path))
        #expect(FileManager.default.fileExists(atPath: lightURL.path))
        let darkSize = (try FileManager.default.attributesOfItem(atPath: darkURL.path)[.size] as? Int) ?? 0
        let wave6DarkSize = (try FileManager.default.attributesOfItem(atPath: wave6DarkURL.path)[.size] as? Int) ?? 0
        let lightSize = (try FileManager.default.attributesOfItem(atPath: lightURL.path)[.size] as? Int) ?? 0
        #expect(darkSize > 1000)
        #expect(wave6DarkSize > 1000)
        #expect(lightSize > 1000)
    }
}
