import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("Wave 3: Calm Edge Rituals & Zero-Prompt Drop Triage", .serialized)
@MainActor
struct CalmRitualsAndDropTriageTests {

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
        let aiDir = tempDir.appendingPathComponent("ai", isDirectory: true)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_wave3_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_wave3_test", customBaseDirectory: aiDir)
        )
        let service = AIAssistantService(transport: transport ?? { _, _, _, _ in "Synthesized brief response." })
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: InMemorySecretStore(),
            aiService: service,
            pluginAIBridge: bridge
        )
        state.selectedProvider = .httpOpenAI
        state.openAIBaseURL = "https://mock.local/v1"
        state.openAIAPIKey = "sk-test"
        state.openAIModel = "gpt-4o-mini"
        return state
    }

    private func makeDate(year: Int = 2026, month: Int = 12, day: Int = 23, hour: Int, minute: Int) throws -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        return try #require(cal.date(from: DateComponents(
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: 0
        )))
    }

    // MARK: - Feature #4: Calm Edge Rituals

    @Test("Pre-meeting brief triggers 10m before event, links resonant note & todo, and stays dismissed across restarts")
    func testPreMeetingBriefAndDismissalPersistence() throws {
        let suite = TestDefaults.uniqueName("wave3_pre_meeting")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave3-premeeting")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = try makeDate(hour: 13, minute: 50)
        let meetingStart = now.addingTimeInterval(10 * 60)
        let meetingEnd = meetingStart.addingTimeInterval(45 * 60)

        let event = CalendarEventItem(
            id: "evt-arch-sync",
            title: "Purah Edge Mesh Architecture Sync",
            location: "Zoom Room 4",
            calendarTitle: "Engineering",
            notes: "Review 10-pod AI mesh rollout and latency benchmarks.",
            startTime: meetingStart,
            endTime: meetingEnd
        )
        let todo = TodoItem(
            title: "Finalize Edge Mesh benchmark deck",
            dueDate: meetingStart,
            isCompleted: false
        )
        let resonantCandidate = PersonalResonanceCandidate(
            id: "note:mesh-1",
            source: .note,
            title: "Edge Mesh Architecture Notes",
            snippet: "10-pod AI mesh latency targets and PurahPluginAIBridge benchmark results.",
            timestamp: now.addingTimeInterval(-3600),
            isPinned: true
        )

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = [event]
        store._todos = [todo]

        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        state.resonanceExternalCandidateProvider = { [resonantCandidate] }
        state.evaluateRituals(store: store, now: now, triggerRailGlowIfClosed: true)

        let brief = try #require(state.activeRitualBrief)
        #expect(brief.kind == .preMeetingBrief)
        #expect(brief.id == "meeting-evt-arch-sync-\(Int(meetingStart.timeIntervalSince1970))")
        #expect(brief.highlights.contains(where: { $0.contains("Edge Mesh Architecture Notes") }))
        #expect(brief.highlights.contains(where: { $0.contains("Finalize Edge Mesh benchmark deck") }))
        #expect(brief.synthesisPrompt.contains("Edge Mesh Architecture Notes"))
        #expect(store.activePluginAlertIds.contains("ai"))

        // Dismissing clears active brief, clears alert, and persists across restart
        state.dismissActiveRitual()
        #expect(state.activeRitualBrief == nil)
        #expect(!store.activePluginAlertIds.contains("ai"))

        let restartedState = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        restartedState.resonanceExternalCandidateProvider = { [resonantCandidate] }
        restartedState.evaluateRituals(store: store, now: now.addingTimeInterval(60), triggerRailGlowIfClosed: true)
        #expect(restartedState.activeRitualBrief == nil)
        #expect(restartedState.dismissedRitualIds.contains(brief.id))
    }

    @Test("Morning Pulse triggers at 08:30 with schedule conflict detection & pinned memory, and Evening Wrap-Up saves clean Markdown to Quick Notes")
    func testMorningPulseAndEveningWrapUp() throws {
        let suite = TestDefaults.uniqueName("wave3_morning_evening")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave3-morning-evening")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let morningNow = try makeDate(hour: 8, minute: 30)
        let e1Start = try makeDate(hour: 9, minute: 30)
        let e1End = try makeDate(hour: 10, minute: 30)
        let e2Start = try makeDate(hour: 10, minute: 30) // back-to-back (0s gap)
        let e2End = try makeDate(hour: 11, minute: 15)

        let events = [
            CalendarEventItem(id: "m1", title: "Design Critique", startTime: e1Start, endTime: e1End),
            CalendarEventItem(id: "m2", title: "Platform Standup", startTime: e2Start, endTime: e2End)
        ]
        let todos = [
            TodoItem(title: "Ship Wave 3 Rituals", dueDate: try makeDate(hour: 11, minute: 0), isCompleted: false),
            TodoItem(title: "Review PR #412", isCompleted: true)
        ]
        let pinnedMemory = PersonalMemoryItem(
            category: .project,
            content: "Purah Wave 3 ships Calm Edge Rituals and Zero-Prompt Triage",
            isPinned: true
        )

        let morningBrief = try #require(AIRitualBriefService.evaluate(
            now: morningNow,
            events: events,
            todos: todos,
            memories: [pinnedMemory],
            resonanceCandidates: [],
            todayTurnCount: 0,
            dismissedIds: []
        ))
        #expect(morningBrief.kind == .morningPulse)
        #expect(morningBrief.id == "morning-2026-12-23")
        #expect(morningBrief.highlights.contains(where: { $0.contains("Design Critique") && $0.contains("Platform Standup") }))
        #expect(morningBrief.highlights.contains(where: { $0.contains("Ship Wave 3 Rituals") }))
        #expect(morningBrief.highlights.contains(where: { $0.contains("Purah Wave 3") }))

        // Evening wrap-up at 19:30 + 1-click Save to Quick Notes
        let eveningNow = try makeDate(hour: 19, minute: 30)
        let bridge = PurahPluginAIBridge()
        let notesDir = tempDir.appendingPathComponent("notes", isDirectory: true)
        let notesState = NotesPluginState(
            storage: ScopedPluginStorage(pluginId: "notes", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "notes", customBaseDirectory: notesDir)
        )
        let notesPlugin = QuickNotesPlugin(state: notesState)
        bridge.register(notesPlugin)

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = []
        store._todos = todos

        let aiState = makeIsolatedState(defaults: defaults, tempDir: tempDir, bridge: bridge)
        aiState.evaluateRituals(store: store, now: eveningNow, triggerRailGlowIfClosed: false)

        let eveningBrief = try #require(aiState.activeRitualBrief)
        #expect(eveningBrief.kind == .eveningWrapUp)
        #expect(eveningBrief.id == "evening-2026-12-23")
        #expect(eveningBrief.markdownNoteBody.contains("# Daily Log — 2026-12-23"))
        #expect(eveningBrief.markdownNoteBody.contains("- [x] Review PR #412"))
        #expect(eveningBrief.markdownNoteBody.contains("- [ ] Ship Wave 3 Rituals"))

        let notesCountBefore = notesState.documents.count
        aiState.saveActiveRitualToNotes(store: store)
        #expect(notesState.documents.count == notesCountBefore + 1)
        #expect(notesState.documents.first?.content.contains("- [x] Review PR #412") == true)
        #expect(aiState.activeRitualBrief == nil)
    }

    @Test("Quiet Hours suppresses rail glow alert while still preparing local brief")
    func testQuietHoursSuppressesRailGlow() throws {
        let suite = TestDefaults.uniqueName("wave3_quiet_hours")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave3-quiet")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = try makeDate(hour: 10, minute: 0) // inside 09:00..12:00 quiet window
        let store = PurahWorkspaceStore(userDefaults: defaults)
        store.quietHours = QuietHours(isEnabled: true, startMinute: 9 * 60, endMinute: 12 * 60)
        store._calendarEvents = [
            CalendarEventItem(id: "q1", title: "Focus Check-in", startTime: now.addingTimeInterval(600), endTime: now.addingTimeInterval(1800))
        ]
        store._todos = []

        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        state.evaluateRituals(store: store, now: now, triggerRailGlowIfClosed: true)

        #expect(state.activeRitualBrief?.kind == .preMeetingBrief)
        #expect(store.isQuietNow(at: now))
        #expect(!store.activePluginAlertIds.contains("ai"))
    }

    // MARK: - Feature #6: Zero-Prompt Drop & Paste Triage

    @Test("AIDropTriageClassifier classifies schedule OCR, error logs, receipts, code, and documents accurately")
    func testDropTriageClassificationHeuristics() throws {
        let poster = AIAttachmentItem(name: "meeting_invite.png", kind: .image, filePath: "/tmp/meeting_invite.png")
        let scheduleResult = AIDropTriageClassifier.classify(
            attachments: [poster],
            ocrSnippets: [poster.id: "产品架构评审会议\n时间：2026-12-23 14:30 PM\n地点：Zoom 会议室"]
        )
        #expect(scheduleResult.category == .scheduleOrInvite)
        #expect(scheduleResult.suggestions.map(\.icon) == ["calendar.badge.plus", "checklist", "note.text.badge.plus"])

        let logFile = AIAttachmentItem(
            name: "build.log",
            kind: .text,
            filePath: "/tmp/build.log",
            textPreview: "2026-12-23 14:00:00 ERROR: Build failed with exit code 1"
        )
        let errorResult = AIDropTriageClassifier.classify(attachments: [logFile], ocrSnippets: [:])
        #expect(errorResult.category == .errorOrDiagnostics)
        #expect(errorResult.suggestions.map(\.icon) == ["stethoscope", "terminal", "tray.and.arrow.down"])

        let receipt = AIAttachmentItem(name: "receipt.png", kind: .image, filePath: "/tmp/receipt.png")
        let receiptResult = AIDropTriageClassifier.classify(
            attachments: [receipt],
            ocrSnippets: [receipt.id: "增值税电子发票\n合计金额: ¥1,280.00\nInvoice Total: $180.00"]
        )
        #expect(receiptResult.category == .tableOrReceipt)
        #expect(receiptResult.suggestions.map(\.icon) == ["tablecells", "note.text", "tray.and.arrow.down"])

        let swiftFile = AIAttachmentItem(name: "Router.swift", kind: .code, filePath: "/tmp/Router.swift")
        let codeResult = AIDropTriageClassifier.classify(attachments: [swiftFile], ocrSnippets: [:])
        #expect(codeResult.category == .codeOrConfig)

        let pdfFile = AIAttachmentItem(name: "Architecture.pdf", kind: .file, filePath: "/tmp/Architecture.pdf")
        let docResult = AIDropTriageClassifier.classify(attachments: [pdfFile], ocrSnippets: [:])
        #expect(docResult.category == .documentOrArticle)
    }

    @Test("Placeholder gating, dynamic OCR upgrade, and zero-token stashToShelf work cleanly")
    func testTriagePlaceholderGatingAndStashToShelf() throws {
        let suite = TestDefaults.uniqueName("wave3_triage_exec")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave3-triage")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sampleFile = tempDir.appendingPathComponent("poster.png")
        try Data("fake-png-bytes".utf8).write(to: sampleFile)

        let bridge = PurahPluginAIBridge()
        let shelfDir = tempDir.appendingPathComponent("shelf", isDirectory: true)
        let shelfState = ShelfPluginState(
            storage: ScopedPluginStorage(pluginId: "shelf", defaults: defaults),
            fileStorage: PurahPluginFileStorage(pluginId: "shelf", customBaseDirectory: shelfDir)
        )
        let shelfPlugin = DropShelfPlugin(state: shelfState)
        bridge.register(shelfPlugin)

        let llmCalls = LockedBox<Int>(0)
        let state = makeIsolatedState(
            defaults: defaults,
            tempDir: tempDir,
            bridge: bridge,
            transport: { _, _, _, _ in
                llmCalls.set(llmCalls.get() + 1)
                return "ok"
            }
        )
        let store = PurahWorkspaceStore(userDefaults: defaults)

        let posterAttachment = AIAttachmentItem(
            name: "poster.png",
            kind: .image,
            filePath: sampleFile.path,
            byteSize: 14
        )
        state.stagedAttachments = [posterAttachment]
        state.currentInputText = "[poster.png]"

        // Initially generalCapture before OCR arrives
        #expect(state.hasOnlyAutoAttachmentPlaceholdersInInput == true)
        #expect(state.triageSuggestions.last?.effect == .stashToShelf)

        // Seeding OCR dynamically upgrades pills to schedule/invite
        state.seedAttachmentOCR("2026-12-23 15:00 PM Architecture Review Zoom Meeting", for: posterAttachment.id)
        #expect(state.triageSuggestions.first?.icon == "calendar.badge.plus")

        // Typing custom prose hides triage pills
        state.currentInputText = "[poster.png] what font is this?"
        #expect(state.hasOnlyAutoAttachmentPlaceholdersInInput == false)

        // Clearing back to placeholder restores gating; stashToShelf moves to Drop Shelf at 0 LLM tokens
        state.currentInputText = "[poster.png]"
        #expect(state.hasOnlyAutoAttachmentPlaceholdersInInput == true)

        let errorLogFile = tempDir.appendingPathComponent("crash.log")
        try Data("ERROR fatal panic".utf8).write(to: errorLogFile)
        let logAttachment = AIAttachmentItem(
            name: "crash.log",
            kind: .text,
            filePath: errorLogFile.path,
            textPreview: "ERROR fatal panic",
            byteSize: 17
        )
        state.stagedAttachments = [logAttachment]
        state.currentInputText = "[crash.log]"

        let stashSuggestion = try #require(state.triageSuggestions.first(where: { $0.effect == .stashToShelf }))
        state.executeTriageSuggestion(stashSuggestion, store: store)

        #expect(state.stagedAttachments.isEmpty)
        #expect(state.currentInputText.isEmpty)
        #expect(state.triageSuggestions.isEmpty)
        #expect(shelfState.files.contains(where: { $0.name == "crash.log" }))
        #expect(store._shelfFiles.contains(where: { $0.name == "crash.log" }))
        #expect(llmCalls.get() == 0)
    }

    // MARK: - UI Snapshot Verification (340pt Dark & 420pt Light)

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

    @Test("UI Snapshot: AIRitualBriefBannerView & zeroPromptTriageStrip render cleanly at 340pt Dark & 420pt Light")
    func testRitualAndDropTriageUISnapshots() throws {
        let suite = TestDefaults.uniqueName("wave3_ui_snapshots")
        let defaults = TestDefaults.make(suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let tempDir = try makeTempDir("purah-wave3-snapshots")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = try makeDate(hour: 13, minute: 50)
        let event = CalendarEventItem(
            id: "snap-evt",
            title: "Purah AI Architecture Sync",
            location: "Zoom Room 4",
            calendarTitle: "Engineering",
            notes: "Review calm rituals & drop triage latency",
            startTime: now.addingTimeInterval(10 * 60),
            endTime: now.addingTimeInterval(45 * 60)
        )
        let todo = TodoItem(title: "Finalize AI Architecture deck", isCompleted: false)
        let resonant = PersonalResonanceCandidate(
            id: "note:arch",
            source: .note,
            title: "AI Architecture Notes",
            snippet: "Zero-token ritual evaluation and local OCR triage pipeline",
            timestamp: now.addingTimeInterval(-7200),
            isPinned: true
        )

        let store = PurahWorkspaceStore(userDefaults: defaults)
        store._calendarEvents = [event]
        store._todos = [todo]

        let state = makeIsolatedState(defaults: defaults, tempDir: tempDir)
        state.resonanceExternalCandidateProvider = { [resonant] }
        state.evaluateRituals(store: store, now: now, triggerRailGlowIfClosed: false)
        #expect(state.activeRitualBrief?.kind == .preMeetingBrief)

        let inviteURL = tempDir.appendingPathComponent("meeting_invite.png")
        try Data("invite".utf8).write(to: inviteURL)
        let inviteAttachment = AIAttachmentItem(
            name: "meeting_invite.png",
            kind: .image,
            filePath: inviteURL.path,
            byteSize: 6
        )
        state.stagedAttachments = [inviteAttachment]
        state.currentInputText = "[meeting_invite.png]"
        state.seedAttachmentOCR("Zoom Meeting Invite 2026-12-23 14:00 PM", for: inviteAttachment.id, now: now)
        #expect(state.hasOnlyAutoAttachmentPlaceholdersInInput)
        #expect(state.triageSuggestions.count == 3)

        let askRole = AIRolePreset.from(action: .ask)
        let outDir = URL(fileURLWithPath: "/Users/char/.optimus/tmp/ses_-e5efd5f1933ffe9o2yjnuQ7Dw", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let darkURL = outDir.appendingPathComponent("wave3_ritual_triage_340_dark.png")
        let lightURL = outDir.appendingPathComponent("wave3_ritual_triage_420_light.png")

        let darkView = AIAssistantThreadView(
            role: askRole,
            state: state,
            store: store,
            cardWidth: 328,
            cardHeight: 408,
            initialComposerExpanded: true
        )
        try renderPNG(darkView, size: CGSize(width: 340, height: 420), isDark: true, accentColor: Color(hex: askRole.colorHex), to: darkURL)

        let lightView = AIAssistantThreadView(
            role: askRole,
            state: state,
            store: store,
            cardWidth: 408,
            cardHeight: 408,
            initialComposerExpanded: true
        )
        try renderPNG(lightView, size: CGSize(width: 420, height: 420), isDark: false, accentColor: Color(hex: askRole.colorHex), to: lightURL)

        #expect(FileManager.default.fileExists(atPath: darkURL.path))
        #expect(FileManager.default.fileExists(atPath: lightURL.path))
        let darkSize = (try FileManager.default.attributesOfItem(atPath: darkURL.path)[.size] as? Int) ?? 0
        let lightSize = (try FileManager.default.attributesOfItem(atPath: lightURL.path)[.size] as? Int) ?? 0
        #expect(darkSize > 1000)
        #expect(lightSize > 1000)
    }
}
