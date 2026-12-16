// Tests/PurahCoreTests/DailyDriverPodFixesTests.swift
import Testing
import Foundation
import AppKit
import SwiftUI
@testable import PurahCore
@testable import PurahUI

@Suite("Daily-Driver Pod Fixes (Todos, Notes, Terminal, Clipboard)")
@MainActor
struct DailyDriverPodFixesTests {

    // MARK: - Helpers

    private func makeIsolatedDefaults(_ prefix: String) -> (suite: String, defaults: UserDefaults) {
        let suite = TestDefaults.uniqueName(prefix)
        let defaults = TestDefaults.make(suite)
        return (suite, defaults)
    }

    private func makeContext(for plugin: any PurahPodPlugin, store: PurahWorkspaceStore) -> PurahPluginContext {
        let pod = plugin.manifest.makeDefaultSlotPod(isEnabled: true)
        return PurahPluginContext(
            pod: pod,
            edge: plugin.manifest.defaultEdge,
            railWidth: 8,
            slotHeight: 240,
            drawerWidth: 340,
            isExpanded: true,
            isPinned: false,
            accentColor: .blue,
            palette: ThemeManager.shared.palette,
            store: store,
            requestExpand: {},
            requestDismiss: {},
            togglePin: {}
        )
    }

    @MainActor
    private final class MockRemindersBackend: RemindersWriteBackend {
        struct Record {
            let baseId: String
            var title: String
            var dueDate: Date?
            var isCompleted: Bool = false
            var recurrence: TodoRecurrence? = nil
        }

        var records: [Record]
        var createdTitles: [String] = []
        var updatedTitles: [(baseId: String, title: String)] = []
        var updatedDueDates: [(baseId: String, dueDate: Date?)] = []
        var deletedIds: [String] = []

        init(records: [Record] = []) {
            self.records = records
        }

        func fetchReminders(scope: RemindersScope) async -> [TodoItem] {
            records.compactMap { rec in
                if scope == .allIncomplete && rec.isCompleted { return nil }
                if scope == .completed && !rec.isCompleted { return nil }
                let ts = rec.dueDate.map { Int($0.timeIntervalSince1970) } ?? 0
                let uniqueId = ts > 0 ? "\(rec.baseId)_\(ts)" : rec.baseId
                return TodoItem(
                    id: uniqueId,
                    title: rec.title,
                    listTitle: "Reminders",
                    listColorHex: "#30D158",
                    dueDate: rec.dueDate,
                    isCompleted: rec.isCompleted,
                    recurrence: rec.recurrence
                )
            }
        }

        func createReminder(title: String) -> TodoItem? {
            createdTitles.append(title)
            let baseId = "ek-created-\(createdTitles.count)"
            let record = Record(baseId: baseId, title: title, dueDate: nil)
            records.append(record)
            return TodoItem(
                id: baseId,
                title: title,
                listTitle: "Reminders",
                listColorHex: "#30D158",
                dueDate: nil,
                isCompleted: false,
                recurrence: nil
            )
        }

        func updateReminderTitle(baseIdentifier: String, title: String) -> Bool {
            updatedTitles.append((baseIdentifier, title))
            guard let idx = records.firstIndex(where: { $0.baseId == baseIdentifier }) else {
                return false
            }
            records[idx].title = title
            return true
        }

        func updateReminderDueDate(baseIdentifier: String, dueDate: Date?) -> Bool {
            updatedDueDates.append((baseIdentifier, dueDate))
            guard let idx = records.firstIndex(where: { $0.baseId == baseIdentifier }) else {
                return false
            }
            records[idx].dueDate = dueDate
            return true
        }

        func deleteReminder(baseIdentifier: String) -> Bool {
            deletedIds.append(baseIdentifier)
            let before = records.count
            records.removeAll { $0.baseId == baseIdentifier }
            return records.count < before
        }

        func toggleReminderCompletion(baseIdentifier: String) -> Bool {
            guard let idx = records.firstIndex(where: { $0.baseId == baseIdentifier }) else {
                return false
            }
            records[idx].isCompleted.toggle()
            return true
        }

        func setReminderRecurrence(baseIdentifier: String, recurrence: TodoRecurrence?) -> Bool {
            guard let idx = records.firstIndex(where: { $0.baseId == baseIdentifier }) else {
                return false
            }
            records[idx].recurrence = recurrence
            return true
        }
    }

    // MARK: - 1. Todos EventKit Write-Back & Composite Mode

    @Test("TodoPlugin supports both composite and stepped drawer modes")
    func testTodoPluginSupportsCompositeAndSteppedModes() {
        let (_, defaults) = makeIsolatedDefaults("todo_modes")
        let storage = ScopedPluginStorage(pluginId: "todo", defaults: defaults)
        let state = TodoPluginState(
            storage: storage,
            remindersService: SystemRemindersSyncService(permissionStatus: { .denied })
        )
        let plugin = TodoPlugin(state: state)
        #expect(plugin.supportedDrawerModes == [.composite, .stepped])
        #expect(plugin.supportedDrawerModes.contains(.composite))
        #expect(plugin.supportedDrawerModes.contains(.stepped))
    }

    @Test("TodoPluginState writes title, due date, and deletion back to EventKit so syncReminders never reverts or resurrects")
    func testTodoWriteBackSurvivesSyncReminders() async throws {
        let (suite, defaults) = makeIsolatedDefaults("todo_writeback")
        defer { defaults.removePersistentDomain(forName: suite) }

        let initialDue = Date(timeIntervalSince1970: 1_770_000_000)
        let updatedDue = Date(timeIntervalSince1970: 1_770_086_400)
        let backend = MockRemindersBackend(records: [
            .init(baseId: "rem-alpha", title: "Draft spec", dueDate: initialDue),
            .init(baseId: "rem-beta", title: "Delete me", dueDate: nil)
        ])
        let service = SystemRemindersSyncService(permissionStatus: { .authorized }, backend: backend)
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todo", defaults: defaults),
            remindersService: service
        )

        await state.syncReminders(into: store)
        #expect(state.todos.count == 2)
        let alphaId = try #require(state.todos.first(where: { $0.title == "Draft spec" })?.id)
        let betaId = try #require(state.todos.first(where: { $0.title == "Delete me" })?.id)

        // 1. Update title -> persisted to EventKit backend & survives re-sync
        state.updateTitle(id: alphaId, title: "Finalize spec")
        #expect(backend.updatedTitles.last?.baseId == "rem-alpha")
        #expect(backend.updatedTitles.last?.title == "Finalize spec")

        // 2. Update due date -> persisted to EventKit backend & survives re-sync
        state.setDueDate(id: alphaId, date: updatedDue)
        #expect(backend.updatedDueDates.last?.baseId == "rem-alpha")
        #expect(backend.updatedDueDates.last?.dueDate == updatedDue)

        // 3. Delete reminder -> removed from EventKit backend & never resurrected on re-sync
        state.removeTodo(id: betaId, store: store)
        #expect(backend.deletedIds == ["rem-beta"])

        await state.syncReminders(into: store)
        #expect(state.todos.count == 1)
        #expect(state.todos.first?.title == "Finalize spec")
        #expect(state.todos.first?.dueDate == updatedDue)

        // 4. Clearing due date writes nil back & survives re-sync
        let resyncedAlphaId = try #require(state.todos.first?.id)
        state.setDueDate(id: resyncedAlphaId, date: nil)
        await state.syncReminders(into: store)
        #expect(state.todos.first?.dueDate == nil)

        // 5. Local-only items never touch the EventKit backend
        state.addTodo(title: "Local scratch task", store: store)
        let localId = try #require(state.todos.first(where: { $0.id.hasPrefix(TodoItem.localIdPrefix) })?.id)
        let updateCountBefore = backend.updatedTitles.count
        let dueCountBefore = backend.updatedDueDates.count
        let deleteCountBefore = backend.deletedIds.count
        state.updateTitle(id: localId, title: "Renamed local task")
        state.setDueDate(id: localId, date: updatedDue)
        state.removeTodo(id: localId, store: store)
        #expect(backend.updatedTitles.count == updateCountBefore)
        #expect(backend.updatedDueDates.count == dueCountBefore)
        #expect(backend.deletedIds.count == deleteCountBefore)
    }

    @Test("TodoPlugin.receiveHandoff creates a real EventKit reminder when authorized and falls back to local-only when denied")
    func testTodoHandoffAuthorizedAndDeniedFallback() async {
        let (suite, defaults) = makeIsolatedDefaults("todo_handoff_ek")
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)

        // Authorized path -> writes through to EventKit backend
        let backend = MockRemindersBackend()
        let authorizedService = SystemRemindersSyncService(permissionStatus: { .authorized }, backend: backend)
        let authState = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todo-auth", defaults: defaults),
            remindersService: authorizedService
        )
        let authPlugin = TodoPlugin(state: authState)
        let authCtx = makeContext(for: authPlugin, store: store)

        let acceptedAuth = authPlugin.receiveHandoff(
            .text("Ship Phase 4.4b\nExtra details", sourcePluginId: "notes"),
            targetId: "new_todo",
            context: authCtx
        )
        #expect(acceptedAuth)
        #expect(backend.createdTitles == ["Ship Phase 4.4b"])
        #expect(authState.todos.contains(where: { $0.title == "Ship Phase 4.4b" && !$0.id.hasPrefix(TodoItem.localIdPrefix) }))

        // Denied path -> falls back to local-only without calling backend
        let deniedBackend = MockRemindersBackend()
        let deniedService = SystemRemindersSyncService(permissionStatus: { .denied }, backend: deniedBackend)
        let deniedState = TodoPluginState(
            storage: ScopedPluginStorage(pluginId: "todo-denied", defaults: defaults),
            remindersService: deniedService
        )
        let deniedPlugin = TodoPlugin(state: deniedState)
        let deniedCtx = makeContext(for: deniedPlugin, store: store)

        let acceptedDenied = deniedPlugin.receiveHandoff(
            .text("Offline reminder", sourcePluginId: "clipboard"),
            targetId: "new_todo",
            context: deniedCtx
        )
        #expect(acceptedDenied)
        #expect(deniedBackend.createdTitles.isEmpty)
        #expect(deniedState.todos.contains(where: { $0.title == "Offline reminder" && $0.id.hasPrefix(TodoItem.localIdPrefix) }))
    }

    // MARK: - 2. Notes UUID Image Naming & Inline Markdown Image Preview

    @Test("Notes pasted images use collision-free UUID filenames (img_<UUID>.png)")
    func testNotesPastedImageUUIDNaming() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-notes-img-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let first = try #require(PurahNotesNSTextView.savePastedImageData(sampleData, to: tempDir))
        let second = try #require(PurahNotesNSTextView.savePastedImageData(sampleData, to: tempDir))

        #expect(first.url != second.url)
        #expect(first.url.lastPathComponent.hasPrefix("img_"))
        #expect(first.url.lastPathComponent.hasSuffix(".png"))
        #expect(second.url.lastPathComponent.hasPrefix("img_"))
        #expect(second.url.lastPathComponent.hasSuffix(".png"))

        let firstUUIDString = String(first.url.lastPathComponent.dropFirst(4).dropLast(4))
        let secondUUIDString = String(second.url.lastPathComponent.dropFirst(4).dropLast(4))
        #expect(UUID(uuidString: firstUUIDString) != nil)
        #expect(UUID(uuidString: secondUUIDString) != nil)
        #expect(firstUUIDString != secondUUIDString)
        #expect(first.markdown == "![Image](\(first.url.lastPathComponent))\n")
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        #expect(FileManager.default.fileExists(atPath: second.url.path))
    }

    @Test("Notes Markdown image parsing and safe path resolution block traversal and handle missing files")
    func testNotesMarkdownImageParsingAndSafePathResolution() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-notes-safeimg-\(UUID().uuidString)", isDirectory: true)
        let assetsDir = tempRoot.appendingPathComponent("assets", isDirectory: true)
        let nestedDir = assetsDir.appendingPathComponent("diagrams", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let validImage = assetsDir.appendingPathComponent("img_demo.png")
        let nestedImage = nestedDir.appendingPathComponent("arch.png")
        let outsideFile = tempRoot.appendingPathComponent("secret.png")
        let escapingSymlink = assetsDir.appendingPathComponent("escape.png")

        try Data("png".utf8).write(to: validImage)
        try Data("png".utf8).write(to: nestedImage)
        try Data("secret".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: escapingSymlink, withDestinationURL: outsideFile)

        // Parsing standalone image syntax
        #expect(
            QuickNotesMarkdownHelper.parseStandaloneImage(from: "![Architecture](img_demo.png)")
                == .init(altText: "Architecture", rawPath: "img_demo.png")
        )
        #expect(
            QuickNotesMarkdownHelper.parseStandaloneImage(from: "![](diagrams/arch.png)")
                == .init(altText: "", rawPath: "diagrams/arch.png")
        )
        #expect(
            QuickNotesMarkdownHelper.parseStandaloneImage(from: "![Caption](img_demo.png \"Diagram\")")
                == .init(altText: "Caption", rawPath: "img_demo.png")
        )
        #expect(
            QuickNotesMarkdownHelper.parseStandaloneImage(from: "![Spaces](<my photo.png>)")
                == .init(altText: "Spaces", rawPath: "my photo.png")
        )
        #expect(QuickNotesMarkdownHelper.parseStandaloneImage(from: "[Not an image](https://example.com)") == nil)
        #expect(QuickNotesMarkdownHelper.parseStandaloneImage(from: "Normal text line") == nil)

        // Safe resolution inside assetsDirectory succeeds
        let resolvedValid = QuickNotesMarkdownHelper.resolveSafeLocalImageURL(
            rawPath: "img_demo.png",
            assetsDirectory: assetsDir
        )
        #expect(resolvedValid?.standardizedFileURL.path == validImage.resolvingSymlinksInPath().standardizedFileURL.path)

        let resolvedNested = QuickNotesMarkdownHelper.resolveSafeLocalImageURL(
            rawPath: "diagrams/arch.png",
            assetsDirectory: assetsDir
        )
        #expect(resolvedNested?.standardizedFileURL.path == nestedImage.resolvingSymlinksInPath().standardizedFileURL.path)

        // Missing file returns nil (graceful fallback)
        #expect(QuickNotesMarkdownHelper.resolveSafeLocalImageURL(rawPath: "missing.png", assetsDirectory: assetsDir) == nil)

        // Traversal, absolute paths, schemes, and escaping symlinks are all blocked
        let unsafePaths = [
            "../secret.png",
            "diagrams/../../secret.png",
            "%2e%2e/secret.png",
            outsideFile.path,
            "~/secret.png",
            "file://\(outsideFile.path)",
            "https://example.com/evil.png",
            "escape.png"
        ]
        for path in unsafePaths {
            #expect(
                QuickNotesMarkdownHelper.resolveSafeLocalImageURL(rawPath: path, assetsDirectory: assetsDir) == nil,
                "Expected unsafe image path '\(path)' to be rejected"
            )
        }

        // InteractiveMarkdownPreviewView parses standalone image into `.image` block
        let md = """
        # Note Title
        ![Diagram](img_demo.png)
        After image
        """
        let blocks = InteractiveMarkdownPreviewView.parseBlocks(from: md)
        #expect(blocks.count == 3)
        if case .image(_, let alt, let path) = blocks[1] {
            #expect(alt == "Diagram")
            #expect(path == "img_demo.png")
        } else {
            Issue.record("Expected second block to be .image, got \(blocks[1])")
        }

        // Missing image view keeps graceful fallback display text
        let missingView = MarkdownLocalImageView(
            altText: "System Diagram",
            rawPath: "does-not-exist.png",
            assetsDirectory: assetsDir,
            accentColor: .yellow
        )
        #expect(missingView.fallbackDisplayText == "System Diagram")
    }

    // MARK: - 3. Terminal Cold-Start Handoff Queue

    @Test("TerminalPlugin enqueues cold-start handoff payloads and flushes them in FIFO order on mount")
    func testTerminalColdStartHandoffQueueAndFlush() {
        let (suite, defaults) = makeIsolatedDefaults("terminal_coldstart")
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let manager = TerminalManager()
        defer {
            manager.stopProcess()
            manager.clearPendingHandoffCommands()
        }

        var delivered: [String] = []
        manager.handoffDeliveryHandler = { cmd in
            delivered.append(cmd)
        }

        let state = TerminalPluginState(storage: ScopedPluginStorage(pluginId: "terminal", defaults: defaults))
        let plugin = TerminalPlugin(state: state, terminalManager: manager)
        let ctx = makeContext(for: plugin, store: store)

        // Cold start: terminalView is nil before drawer mounts
        #expect(manager.terminalView == nil)

        let firstAccepted = plugin.receiveHandoff(.text("echo one", sourcePluginId: "notes"), targetId: "send", context: ctx)
        let secondAccepted = plugin.receiveHandoff(.text("echo two\necho three", sourcePluginId: "clipboard"), targetId: "send", context: ctx)

        #expect(firstAccepted)
        #expect(secondAccepted)
        #expect(delivered.isEmpty)
        #expect(manager.pendingHandoffCommands == ["echo one", "echo two echo three"])

        // Mount terminal view -> queue flushes automatically in FIFO order
        let coordinator = TerminalManagerCoordinator()
        manager.ensureTerminalView(
            delegate: coordinator,
            fontFamily: "SF Mono",
            fontSize: 12.0,
            palette: ThemeManager.shared.palette
        )

        #expect(manager.terminalView != nil)
        #expect(manager.pendingHandoffCommands.isEmpty)
        #expect(delivered == ["echo one", "echo two echo three"])

        // Warm path: subsequent handoff delivers immediately without queueing
        let thirdAccepted = plugin.receiveHandoff(.text("pwd", sourcePluginId: "notes"), targetId: "send", context: ctx)
        #expect(thirdAccepted)
        #expect(manager.pendingHandoffCommands.isEmpty)
        #expect(delivered == ["echo one", "echo two echo three", "pwd"])
    }

    // MARK: - 4. Clipboard Opt-In Privacy Exclusion & Pause Toggle

    @Test("Clipboard password-manager exclusion is opt-in (default OFF) and skips transient/password-manager clips when ON")
    func testClipboardOptInPasswordManagerExclusion() {
        let (suite, defaults) = makeIsolatedDefaults("clipboard_privacy")
        defer { defaults.removePersistentDomain(forName: suite) }

        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        let storage = ScopedPluginStorage(pluginId: "clipboard", defaults: defaults)
        let state = ClipboardPluginState(storage: storage, service: service)

        // Default OFF
        #expect(state.excludePasswordManagers == false)
        #expect(service.excludePasswordManagers == false)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        service.syncChangeCount(with: pb)

        service.frontmostBundleIdentifierProvider = { "com.1password.1password" }

        // 1. Default OFF: transient type and password manager copies ARE recorded
        pb.clearContents()
        pb.setString("my-normal-password-copy", forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        service.checkPasteboard(pb)
        #expect(service.history.count == 1)
        #expect(service.fullText(for: service.history[0]) == "my-normal-password-copy")

        // 2. Enable opt-in exclusion and verify persistence across state reload
        state.updateExcludePasswordManagers(true)
        #expect(service.excludePasswordManagers == true)

        let reloadedState = ClipboardPluginState(storage: storage, service: service)
        #expect(reloadedState.excludePasswordManagers == true)

        // 2a. Transient type from a normal app is skipped when ON
        service.frontmostBundleIdentifierProvider = { "com.apple.TextEdit" }
        pb.clearContents()
        pb.setString("transient-secret", forType: .string)
        pb.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        service.checkPasteboard(pb)
        #expect(service.history.count == 1)

        // 2b. Every supported password manager bundle ID is skipped when ON
        let passwordManagers = [
            "com.apple.Passwords",
            "com.1password.1password",
            "com.agilebits.onepassword7",
            "com.bitwarden.desktop",
            "org.keepassxc.keepassxc",
            "com.apple.keychainaccess"
        ]
        for bundleId in passwordManagers {
            service.frontmostBundleIdentifierProvider = { bundleId }
            pb.clearContents()
            pb.setString("secret-from-\(bundleId)", forType: .string)
            service.checkPasteboard(pb)
        }
        #expect(service.history.count == 1)

        // 2c. Normal copy from a regular app is still recorded when ON
        service.frontmostBundleIdentifierProvider = { "com.apple.TextEdit" }
        pb.clearContents()
        pb.setString("regular-note-text", forType: .string)
        service.checkPasteboard(pb)
        #expect(service.history.count == 2)
        #expect(service.fullText(for: service.history[0]) == "regular-note-text")
    }

    @Test("Clipboard pause toggle stops recording while paused and resumes cleanly without retroactive capture")
    func testClipboardPauseToggle() {
        let (suite, defaults) = makeIsolatedDefaults("clipboard_pause")
        defer { defaults.removePersistentDomain(forName: suite) }

        let (service, cleanup) = SystemClipboardSyncService.createIsolatedTestService()
        defer { cleanup() }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let state = ClipboardPluginState(
            storage: ScopedPluginStorage(pluginId: "clipboard", defaults: defaults),
            service: service
        )
        let plugin = ClipboardPlugin(state: state)
        let ctx = makeContext(for: plugin, store: store)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        service.syncChangeCount(with: pb)
        service.frontmostBundleIdentifierProvider = { "com.apple.TextEdit" }

        #expect(state.isPaused == false)
        #expect(plugin.headerAccessory(context: ctx)?.text == "0")

        // Pause recording
        state.setPaused(true, pasteboard: pb)
        #expect(state.isPaused == true)
        #expect(service.isPaused == true)
        #expect(plugin.headerAccessory(context: ctx)?.text == "clipboard.pausedBadge".localized)

        // Copy while paused (both polled and unpolled) -> must not be recorded
        pb.clearContents()
        pb.setString("copied-while-paused-polled", forType: .string)
        service.checkPasteboard(pb)
        #expect(service.history.isEmpty)

        pb.clearContents()
        pb.setString("copied-while-paused-unpolled", forType: .string)

        // Resume recording -> unpolled paused copy must not be captured retroactively
        state.setPaused(false, pasteboard: pb)
        #expect(state.isPaused == false)
        #expect(service.isPaused == false)
        service.checkPasteboard(pb)
        #expect(service.history.isEmpty)

        // New copy after resume IS recorded
        pb.clearContents()
        pb.setString("copied-after-resume", forType: .string)
        service.checkPasteboard(pb)
        #expect(service.history.count == 1)
        #expect(service.fullText(for: service.history[0]) == "copied-after-resume")
    }
}
