// Tests/PurahCoreTests/Phase9ContinuousTimelineAndChaptersTests.swift
import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

private final class RecordedTurnRequestsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [AIExecutionRequest] = []

    func append(_ request: AIExecutionRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }

    var snapshot: [AIExecutionRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

@Suite("Phase 9.2 · Continuous Personal Assistant Timeline, Invisible Chapters & Stateless Workflows", .serialized)
@MainActor
struct Phase9ContinuousTimelineAndChaptersTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p92_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitForStreamingIdle(_ state: AIAssistantPluginState) async throws {
        for _ in 0..<80 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test("Automatic chapter boundary splits inference context after >= 2h idle gap and across calendar days while keeping full timeline and distilling episodic memory")
    func testAutomaticChapterBoundariesIdleGapAndNewDay() async throws {
        let tempDir = try makeTempDir("auto_chapters")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p92_auto_chapters")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p92_ch", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p92_ch", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_p92_ch",
            customStorage: fileStorage,
            retentionPeriod: .never
        )
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)

        let recorded = RecordedTurnRequestsBox()
        let fakeService = AIAssistantService(transport: { req, onCLISessionId, onServedModel, onChunk in
            recorded.append(req)
            onCLISessionId?("cli-session-\(recorded.snapshot.count)")
            onServedModel?("mock-assistant-92")
            let reply = "Reply #\(recorded.snapshot.count)"
            onChunk?(reply)
            return reply
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            aiService: fakeService,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        state.selectedProvider = .localCLI
        state.selectedCLI = .claude
        state.selectedRoleId = AIQuickActionType.ask.id

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 9, minute: 0))!

        // Chapter 1: Two turns within 10 minutes -> NO chapter boundary
        state.sendPrompt("Design the Envoy mTLS gateway topology", role: AIRolePreset.from(action: .ask), now: baseDate)
        try await waitForStreamingIdle(state)

        let tenMinutesLater = baseDate.addingTimeInterval(600)
        state.sendPrompt("Add rate limiting on port 8443", role: AIRolePreset.from(action: .ask), now: tenMinutesLater)
        try await waitForStreamingIdle(state)

        let afterTwoTurns = try #require(state.activeSession?.messages)
        #expect(afterTwoTurns.filter(\.isChapterBoundary).isEmpty)
        #expect(state.activeSession?.cliSessionId == "cli-session-2")
        let secondReq = try #require(recorded.snapshot.last)
        #expect(secondReq.messages.count == 3, "Within 2h same-day window, prior chapter turns are sent in history")
        #expect(secondReq.resumeCLISessionId == "cli-session-1")

        // Chapter 2: 2h 5m idle gap -> Automatic `.idleGap` boundary inserted, Chapter 1 distilled into PersonalMemoryStore, CLI resume cleared!
        let afterIdleGap = tenMinutesLater.addingTimeInterval(AIChatSession.defaultChapterIdleInterval + 300)
        state.sendPrompt("Switch topic: help me plan a Tokyo trip", role: AIRolePreset.from(action: .ask), now: afterIdleGap)
        try await waitForStreamingIdle(state)

        let afterGapMessages = try #require(state.activeSession?.messages)
        let boundaries1 = afterGapMessages.filter(\.isChapterBoundary)
        #expect(boundaries1.count == 1)
        #expect(boundaries1.first?.chapterReason == .idleGap)
        // Visible timeline retains all earlier messages + boundary + new turn!
        #expect(afterGapMessages.contains(where: { $0.content.contains("Envoy mTLS gateway") }))

        let thirdReq = try #require(recorded.snapshot.last)
        #expect(thirdReq.resumeCLISessionId == nil, "New chapter must start fresh CLI session without resuming old cliSessionId")
        #expect(thirdReq.messages.count == 1, "activeChapterMessages must exclude pre-boundary messages from LLM inference")
        #expect(!thirdReq.messages[0].content.contains("port 8443"))

        // Verify Chapter 1 was distilled into PersonalMemoryStore episodic digests!
        let digestsAfterGap = memoryStore.episodicDigests()
        #expect(digestsAfterGap.count == 1)
        #expect(digestsAfterGap.first?.summary.contains("Envoy mTLS") == true)

        // Chapter 3: Next calendar day (even if < 2h elapsed across midnight, e.g. 23:30 -> 00:15) -> `.newDay` boundary!
        let lateNight = cal.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: 23, minute: 30))!
        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }),
           let lastIdx = state.sessions[sIdx].messages.indices.last {
            state.sessions[sIdx].messages[lastIdx].timestamp = lateNight
        }
        let afterMidnight = cal.date(from: DateComponents(year: 2026, month: 6, day: 11, hour: 0, minute: 15))!
        let insertedNewDay = state.insertChapterBoundaryIfNeeded(now: afterMidnight, calendar: cal)
        #expect(insertedNewDay == true)

        let activeSessionAfterMidnight = try #require(state.activeSession)
        let allBoundaries = activeSessionAfterMidnight.messages.filter(\.isChapterBoundary)
        #expect(allBoundaries.count == 2)
        #expect(allBoundaries.last?.chapterReason == .newDay)
        let activeAfterMidnight = state.activeChapterMessages(in: state.activeSession?.messages ?? [])
        #expect(activeAfterMidnight.isEmpty)
        #expect(memoryStore.episodicDigests().count == 2)
    }

    @Test("Manual startNewTopic() is idempotent on empty or already-divided timeline, resets cliSessionId & rollingSummary, and isolates inference")
    func testManualStartNewTopicIdempotencyAndContextIsolation() async throws {
        let tempDir = try makeTempDir("manual_topic")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p92_manual_topic")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p92_manual", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p92_manual", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p92_manual", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)

        let recorded = RecordedTurnRequestsBox()
        let fakeService = AIAssistantService(transport: { req, onCLISessionId, _, onChunk in
            recorded.append(req)
            onCLISessionId?("cli-topic-run-\(recorded.snapshot.count)")
            onChunk?("Acknowledged.")
            return "Acknowledged."
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            aiService: fakeService,
            memoryStore: memoryStore
        )
        state.selectedProvider = .localCLI
        state.selectedCLI = .claude
        state.selectedRoleId = AIQuickActionType.ask.id

        // 1. Empty timeline: startNewTopic() is a strict no-op
        #expect(state.startNewTopic() == false)
        #expect(state.activeSession?.messages.isEmpty == true)

        // 2. Send a substantive turn and seed rollingSummary
        state.sendPrompt("First topic: CoreAudio ring buffer sizing", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)
        if let sIdx = state.sessions.firstIndex(where: { $0.id == state.activeSessionId }) {
            state.sessions[sIdx].rollingSummary = "Old chapter summary about CoreAudio"
            state.sessions[sIdx].lastConsolidatedMessageCount = 2
        }
        #expect(state.activeSession?.cliSessionId == "cli-topic-run-1")

        // 3. Click New Topic once -> inserts `.manualNewTopic` boundary, clears cliSessionId & rollingSummary
        #expect(state.startNewTopic() == true)
        #expect(state.activeSession?.cliSessionId == nil)
        #expect(state.activeSession?.rollingSummary == nil)
        #expect(state.activeSession?.lastConsolidatedMessageCount == 0)
        #expect(state.activeSession?.messages.last?.isChapterBoundary == true)
        #expect(state.activeSession?.messages.last?.chapterReason == .manualNewTopic)
        #expect(memoryStore.episodicDigests().count == 1)

        // 4. Repeated clicks on New Topic are idempotent -> ZERO duplicate boundaries!
        #expect(state.startNewTopic() == false)
        #expect(state.startNewTopic() == false)
        let boundaryCount = state.activeSession?.messages.filter(\.isChapterBoundary).count ?? 0
        #expect(boundaryCount == 1)

        // 5. Next turn starts with fresh context window (excludes old rollingSummary and old messages)
        state.sendPrompt("Second topic: Metal shader compilation", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)

        let postTopicReq = try #require(recorded.snapshot.last)
        #expect(postTopicReq.resumeCLISessionId == nil)
        #expect(postTopicReq.messages.count == 1)
        #expect(postTopicReq.systemPromptOverride?.contains("Old chapter summary") != true)
        // Visible timeline still keeps all 5 items (u1, a1, boundary, u2, a2)
        #expect(state.activeSession?.messages.count == 5)
    }

    @Test("Stateless Translate / Polish workflow turns execute in workflowMessages without polluting Personal Assistant timeline, and promoteWorkflowResultToAssistant hands off cleanly")
    func testStatelessWorkflowBufferIsolationAndHandoff() async throws {
        let tempDir = try makeTempDir("workflow_isolation")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p92_workflow")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p92_wf", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p92_wf", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p92_wf", customStorage: fileStorage)

        let fakeService = AIAssistantService(transport: { req, _, _, onChunk in
            let text = req.messages.last?.content ?? ""
            let out = text.contains("Bonjour") ? "Hello world" : "Assistant answer"
            onChunk?(out)
            return out
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            aiService: fakeService
        )

        // 1. Personal Assistant turn lands in activeSession.messages
        state.selectedRoleId = AIQuickActionType.ask.id
        state.sendPrompt("Explain Swift 6 actors", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)

        #expect(state.activeSession?.messages.count == 2)
        #expect(state.workflowMessages.isEmpty)

        // 2. Translate & Polish workflow turns land ONLY in workflowMessages, leaving Personal Assistant timeline untouched!
        let translateRole = AIRolePreset.from(action: .translate)
        state.selectedRoleId = translateRole.id
        state.sendPrompt("Bonjour le monde", role: translateRole, originalSelection: "Bonjour le monde")
        try await waitForStreamingIdle(state)

        let polishRole = AIRolePreset.from(action: .polish)
        state.selectedRoleId = polishRole.id
        state.sendPrompt("Bonjour polished draft", role: polishRole, originalSelection: "Bonjour polished draft")
        try await waitForStreamingIdle(state)

        #expect(state.activeSession?.messages.count == 2, "Stateless workflow turns must NEVER pollute Personal Assistant timeline")
        #expect(state.workflowMessages.count == 4)
        #expect(state.workflowSteps.count == 2)
        #expect(state.latestAssistantMessage(for: translateRole.id)?.content == "Hello world")

        // 3. 1-click `Continue in Assistant` handoff switches to `ask` and prefills composer without auto-sending
        state.promoteWorkflowResultToAssistant("Hello world", roleTitle: translateRole.title)
        #expect(state.selectedRoleId == AIQuickActionType.ask.id)
        #expect(state.currentInputText == "Hello world")
        #expect(state.activeSession?.messages.count == 2)
    }

    @Test("Per-message isStarred persists across transcript reload and Search & Starred queries match timeline messages without surfacing internal episodic digests")
    func testMessageStarPersistenceAndSearchLookup() throws {
        let tempDir = try makeTempDir("star_search")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p92_star_search")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p92_search", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p92_search", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p92_search", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )

        let msg1 = AIChatMessage(role: .user, content: "Configure Postgres connection pool")
        let msg2 = AIChatMessage(role: .assistant, content: "Set max_connections = 200 in postgresql.conf.")
        let boundary = AIChatMessage(role: .system, content: "", isChapterBoundary: true, chapterReason: .manualNewTopic)
        let msg3 = AIChatMessage(role: .user, content: "Review NSHostingView layout constraints")

        var session = try #require(state.activeSession)
        session.messages = [msg1, msg2, boundary, msg3]
        state.persistSession(session)

        memoryStore.saveEpisodicDigest(AISessionEpisodicDigest(
            id: "ep-k8s-1",
            title: "Cilium eBPF Datapath",
            summary: "Migrated cluster kube-proxy replacement to Cilium eBPF.",
            keywords: ["cilium", "ebpf"],
            turnCount: 4
        ))

        // Toggle star on msg2 and verify round-trip persistence across cold start
        state.toggleStarMessage(id: msg2.id)
        #expect(state.activeSession?.messages.first(where: { $0.id == msg2.id })?.isStarred == true)

        let reloadedRepo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p92_search", customStorage: fileStorage)
        let reloadedState = AIAssistantPluginState(
            storage: storage,
            repository: reloadedRepo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        let reloadedMsg2 = try #require(reloadedState.activeSession?.messages.first(where: { $0.id == msg2.id }))
        #expect(reloadedMsg2.isStarred == true)

        // Search & Starred filtering:
        #expect(AISearchFilterTab.allCases == [.all, .starred])

        // 1. Starred tab returns only msg2 (never unstarred turns or chapter boundaries)
        let starredOnly = reloadedState.searchAndSavedResults(query: "", filter: .starred)
        #expect(starredOnly.count == 1)
        if case .timelineMessage(_, _, let m) = starredOnly.first {
            #expect(m.id == msg2.id)
        } else {
            Issue.record("Expected starred timeline message")
        }

        // 2. Query matching timeline message
        let pgHits = reloadedState.searchAndSavedResults(query: "postgresql.conf", filter: .all)
        #expect(pgHits.count == 1)

        // 3. Episodic digests stay silent in PersonalMemoryStore and are not surfaced in user Search UI
        let digestHits = reloadedState.searchAndSavedResults(query: "Cilium eBPF", filter: .all)
        #expect(digestHits.isEmpty)
        #expect(memoryStore.episodicDigests().contains(where: { $0.id == "ep-k8s-1" }))

        // 4. Selecting a message from Search & Starred while in a transform role switches back to Assistant and sets scrollToMessageId
        reloadedState.selectedRoleId = AIQuickActionType.translate.id
        let nonceBefore = reloadedState.scrollToMessageNonce
        reloadedState.requestScrollToMessage(msg2.id)
        #expect(reloadedState.selectedRoleId == AIQuickActionType.ask.id)
        #expect(reloadedState.scrollToMessageId == msg2.id)
        #expect(reloadedState.scrollToMessageNonce == nonceBefore + 1)

        // 5. Render smoke test for AIAssistantThreadView & AISearchAndSavedOverlayView at compact 130pt height
        let store = PurahWorkspaceStore(userDefaults: defaults)
        let threadView = AIAssistantThreadView(
            role: AIRolePreset.from(action: .ask),
            state: reloadedState,
            store: store,
            cardHeight: 130
        )
        let overlayView = AISearchAndSavedOverlayView(state: reloadedState, store: store)
        _ = threadView.body
        _ = overlayView.body
    }

    @Test("Zero Unicode emojis exist in Phase 9.2 AI UI sources and Phase 9.2 localization entries")
    func testZeroUnicodeEmojisInNewUIAndLocalization() throws {
        let isBannedEmojiScalar: (Unicode.Scalar) -> Bool = { scalar in
            switch scalar.value {
            case 0x1F300...0x1FAFF, // Misc Symbols/Pictographs, Emoticons, Transport, Supplemental Symbols
                 0x2600...0x27BF,   // Misc Symbols & Dingbats (✨, ★, ✏️, 🌐, etc.)
                 0xFE0F:            // Emoji variation selector-16
                return true
            default:
                return false
            }
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let filesToAudit = [
            "Sources/PurahUI/DrawerPanels/AIAssistantThreadView.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantRoleWorkbenchView.swift",
            "Sources/PurahUI/DrawerPanels/AIAssistantDrawerView.swift",
            "Sources/PurahUI/Plugins/BuiltIn/AIAssistantPlugin.swift"
        ]

        var codeViolations: [String] = []
        for relative in filesToAudit {
            let url = repoRoot.appendingPathComponent(relative)
            let raw = try String(contentsOf: url, encoding: .utf8)
            for (idx, line) in raw.components(separatedBy: .newlines).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if line.unicodeScalars.contains(where: isBannedEmojiScalar) {
                    codeViolations.append("\(relative):\(idx + 1): \(trimmed)")
                }
            }
        }
        #expect(codeViolations.isEmpty, "Found Unicode emojis in AI UI source code or comments: \(codeViolations)")

        let phase92Keys = [
            "ai.mode.assistant",
            "ai.header.newTopic",
            "ai.header.resetWorkflow",
            "ai.header.searchAndSaved",
            "ai.chapter.newTopic",
            "ai.thread.welcomeTitle",
            "ai.thread.welcomeSubtitle",
            "ai.thread.prompt1",
            "ai.thread.prompt2",
            "ai.thread.prompt3",
            "ai.thread.composerPlaceholder",
            "ai.thread.sendHelp",
            "ai.turn.starHelp",
            "ai.workflow.continueInAssistant",
            "ai.workflow.continueInAssistantHelp",
            "ai.search.placeholder",
            "ai.search.tab.all",
            "ai.search.tab.starred",
            "ai.search.empty",
            "ai.search.roleUser",
            "ai.stepped.run",
            "ai.stepped.reset",
            "ai.stepped.openSettings",
            "ai.search.exportedTo",
            "ai.time.justNow",
            "ai.time.minutesAgo",
            "ai.time.hoursAgo",
            "ai.time.daysAgo",
            "ai.settings.transformLabel",
            "ai.settings.transformHelp",
            "ai.settings.timeline.cardTitle",
            "ai.settings.timeline.cardSubtitle",
            "ai.settings.retentionForever",
            "ai.settings.timelineTurnsSummary",
            "ai.settings.clearUnstarredTurns",
            "ai.settings.clearUnstarredTurnsHelp",
            "ai.settings.starredTurnsImmune",
            "calendar.appleCalendar",
            "todo.openSettings",
            "todo.syncRemindersHelp",
            "notes.settings.clearUnstarred",
            "notes.settings.clearUnstarredHelp"
        ]

        let loc = TestDefaults.makeLocalizationManager("p92_emoji_audit")
        for lang in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = lang
            for key in phase92Keys {
                let val = loc.localized(key)
                #expect(val != key, "Missing translation for \(key) in \(lang.rawValue)")
                #expect(
                    !val.unicodeScalars.contains(where: isBannedEmojiScalar),
                    "Found Unicode emoji in \(lang.rawValue) localization for \(key): \(val)"
                )
            }
        }
    }

    @Test("Drops and handoffs onto non-transform roles stage into active continuous timeline without wiping messages or creating New Chat")
    func testDropAndHandoffPreserveActiveContinuousTimeline() async throws {
        let tempDir = try makeTempDir("drop_preserve_timeline")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p94_drop_preserve")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p94_drop", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p94_drop", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p94_drop", customStorage: fileStorage)
        let fakeService = AIAssistantService(transport: { _, _, _, onChunk in
            onChunk?("Initial reply")
            return "Initial reply"
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            aiService: fakeService
        )
        state.selectedRoleId = AIQuickActionType.ask.id
        let originalSessionId = state.activeSessionId

        state.sendPrompt("Keep this conversation intact", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)
        #expect(state.activeSession?.messages.count == 2)

        let pb = NSPasteboard.withUniqueName()
        pb.clearContents()
        pb.setString("Dropped snippet", forType: .string)
        #expect(state.ingestDropFromDrag(pasteboard: pb, target: .timelineComposer) == true)
        #expect(state.activeSessionId == originalSessionId)
        #expect(state.sessions.count == 1)
        #expect(state.activeSession?.messages.count == 2)
        #expect(state.currentInputText == "Dropped snippet")

        state.currentInputText = ""
        #expect(state.stageHandoff(text: "Handoff from Notes") == true)
        #expect(state.activeSessionId == originalSessionId)
        #expect(state.sessions.count == 1)
        #expect(state.activeSession?.messages.count == 2)
        #expect(state.currentInputText == "Handoff from Notes")
    }

    @Test("clearUnstarredTimelineTurns distills unstarred turns into episodic memory, keeps starred turns, and preserves active session")
    func testClearUnstarredTimelineTurnsAndLegacyOllamaMigration() throws {
        let tempDir = try makeTempDir("timeline_maintenance")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("p94_timeline_maint")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_p94_maint", defaults: defaults)
        storage.set(AIProviderKind.httpOllama.rawValue, forKey: "selectedProvider")
        storage.set("http://127.0.0.1:11434", forKey: "ollamaBaseURL")
        storage.set("qwen2.5-coder:7b", forKey: "ollamaModel")

        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p94_maint", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p94_maint", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )

        #expect(state.selectedProvider == .httpOpenAI)
        let activeProfile = state.activeHTTPProfile(for: .openAICompatible)
        #expect(activeProfile.name == "Local Ollama")
        #expect(activeProfile.baseURL == "http://127.0.0.1:11434/v1")
        #expect(activeProfile.model == "qwen2.5-coder:7b")

        let activeId = state.activeSessionId
        let u1 = AIChatMessage(role: .user, content: "Audit Metal pipeline descriptors for zero-copy buffers")
        let a1 = AIChatMessage(role: .assistant, content: "Use MTLStorageModeShared on Apple Silicon unified memory.")
        var a2 = AIChatMessage(role: .assistant, content: "Starred reference: pin heap hazard tracking mode.")
        a2.isStarred = true

        var session = try #require(state.activeSession)
        session.title = "Metal Pipeline Audit"
        session.messages = [u1, a1, a2]
        state.persistSession(session)

        #expect(state.timelineTurnCount == 3)
        #expect(state.starredTimelineTurnCount == 1)

        state.clearUnstarredTimelineTurns()

        #expect(state.activeSessionId == activeId)
        #expect(state.timelineTurnCount == 1)
        #expect(state.starredTimelineTurnCount == 1)
        #expect(state.activeSession?.messages.map(\.id) == [a2.id])
        #expect(!memoryStore.episodicDigests().isEmpty)
    }
}
