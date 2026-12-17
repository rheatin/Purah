import Testing
import Foundation
import SwiftUI
@testable import PurahCore
@testable import PurahUI

private final class CallCounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int = 0
    private var capturedPrompts: [String] = []
    private var capturedSystemPrompts: [String] = []

    func record(prompt: String = "", systemPrompt: String = "") {
        lock.lock()
        count += 1
        capturedPrompts.append(prompt)
        capturedSystemPrompts.append(systemPrompt)
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    var prompts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return capturedPrompts
    }

    var systemPrompts: [String] {
        lock.lock()
        defer { lock.unlock() }
        return capturedSystemPrompts
    }
}

@Suite("Phase 8.3: Three-Layer Session Storage & Ambient Personal Memory Tests")
struct Phase8MemoryAndSessionStorageTests {

    private func makeTempDir(_ prefix: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_p83_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("AIChatSession uses updatedAt for retention and distills episodic digest before pruning")
    @MainActor
    func testSessionUpdatedAtRetentionAndDistillBeforePrune() throws {
        let tempDir = makeTempDir("retention")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p83_retention"))
        let storage = ScopedPluginStorage(pluginId: "ai_p83_ret", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p83_ret", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_p83_ret",
            customStorage: fileStorage,
            retentionPeriod: .never
        )
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        state.retentionPeriod = .never

        let now = Date()
        let fortyFiveDaysAgo = now.addingTimeInterval(-45 * 86_400)
        let fortyDaysAgo = now.addingTimeInterval(-40 * 86_400)
        let twoDaysAgo = now.addingTimeInterval(-2 * 86_400)

        // 1. Multi-day active thread: created 45 days ago, updated 2 days ago -> MUST SURVIVE 30-day retention!
        let activeLongLived = AIChatSession(
            id: "active-multiday",
            title: "Purah Architecture Thread",
            messages: [
                AIChatMessage(role: .user, content: "Design the SQLite FTS5 schema"),
                AIChatMessage(role: .assistant, content: "Use WAL mode with unicode61 tokenizer.")
            ],
            createdAt: fortyFiveDaysAgo,
            updatedAt: twoDaysAgo,
            isFavorite: false,
            providerKind: .httpOpenAI
        )
        state.persistSession(activeLongLived)

        // 2. Truly stale unstarred thread: created 45 days ago, updated 40 days ago -> MUST EXPIRE AND DISTILL!
        let staleSubstantive = AIChatSession(
            id: "stale-substantive",
            title: "Kubernetes Ingress Migration",
            messages: [
                AIChatMessage(role: .user, content: "Migrate staging cluster from nginx-ingress to Envoy Gateway"),
                AIChatMessage(role: .assistant, content: "Completed HTTPRoute manifests for api.purah.internal on port 8443.")
            ],
            createdAt: fortyFiveDaysAgo,
            updatedAt: fortyDaysAgo,
            isFavorite: false,
            providerKind: .httpAnthropic
        )
        state.persistSession(staleSubstantive)

        // 3. Stale empty placeholder (< 2 messages) -> MUST EXPIRE WITHOUT POLLUTING EPISODIC DIGESTS!
        let stalePlaceholder = AIChatSession(
            id: "stale-empty",
            title: "New Chat",
            messages: [],
            createdAt: fortyFiveDaysAgo,
            updatedAt: fortyDaysAgo,
            isFavorite: false,
            providerKind: .appleIntelligence
        )
        repo.insert(stalePlaceholder)
        state.sessions = repo.items

        #expect(transcriptStore.hasTranscript(sessionId: "stale-substantive"))
        #expect(activeLongLived.timestamp == twoDaysAgo)

        state.retentionPeriod = .thirtyDays
        state.pruneExpiredSessions(now: now)

        #expect(state.sessions.contains(where: { $0.id == "active-multiday" }),
                "Session with old createdAt but recent updatedAt must survive retention cleanup")
        #expect(!state.sessions.contains(where: { $0.id == "stale-substantive" }))
        #expect(!state.sessions.contains(where: { $0.id == "stale-empty" }))
        #expect(!transcriptStore.hasTranscript(sessionId: "stale-substantive"),
                "Expired session transcript file must be deleted on prune")

        let digests = memoryStore.episodicDigests()
        #expect(digests.count == 1)
        let digest = try #require(digests.first)
        #expect(digest.id == "stale-substantive")
        #expect(digest.title == "Kubernetes Ingress Migration")
        #expect(digest.summary.contains("Envoy Gateway"))

        let recalled = memoryStore.recallPromptBlock(query: "Envoy Gateway api.purah.internal", now: now)
        #expect(recalled.contains("Kubernetes Ingress Migration"))
        #expect(recalled.contains("Envoy Gateway"))
    }

    @Test("Lazy per-session transcript storage migrates legacy index.json and counts bytes under PluginStorageScanner Data")
    @MainActor
    func testLazyTranscriptSplitLegacyMigrationAndStorageAccounting() throws {
        let tempDir = makeTempDir("transcripts")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let defaults = TestDefaults.make(TestDefaults.uniqueName("p83_transcripts"))
        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai", customBaseDirectory: tempDir)

        // Write a pre-8.3 legacy `index.json` where full `messages` live inline for multiple sessions.
        let legacyActive = AIChatSession(
            id: "legacy-active",
            title: "Active Session",
            messages: [
                AIChatMessage(role: .user, content: "First active question"),
                AIChatMessage(role: .assistant, content: "First active answer", resolvedModel: "claude-sonnet-4")
            ],
            providerKind: .httpAnthropic
        )
        let legacyArchived = AIChatSession(
            id: "legacy-archived",
            title: "Archived Deep Dive",
            messages: [
                AIChatMessage(role: .user, content: "Explain zero-copy ring buffers in Rust"),
                AIChatMessage(role: .assistant, content: "Use atomic head/tail cursors with Acquire/Release ordering.", resolvedModel: "gpt-4o")
            ],
            providerKind: .httpOpenAI
        )
        let legacyData = try JSONEncoder().encode([legacyActive, legacyArchived])
        try legacyData.write(to: fileStorage.rootDirectory.appendingPathComponent("index.json"), options: .atomic)

        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai", customStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        _ = memoryStore.addManual(category: .preference, content: "Prefer explicit Sendable conformances")

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )

        // Both transcripts were migrated to `<aiDataDir>/transcripts/<id>.json`.
        #expect(transcriptStore.hasTranscript(sessionId: "legacy-active"))
        #expect(transcriptStore.hasTranscript(sessionId: "legacy-archived"))

        // Cold start keeps inactive session messages unloaded in memory AND dehydrated in `index.json`!
        let inactiveInMemory = try #require(state.sessions.first(where: { $0.id == "legacy-archived" }))
        #expect(inactiveInMemory.messages.isEmpty, "Inactive session must remain lazy on cold start")
        #expect(inactiveInMemory.effectiveMessageCount == 2)
        #expect(inactiveInMemory.answeredModels == ["gpt-4o"])

        let onDiskIndex = try JSONDecoder().decode(
            [AIChatSession].self,
            from: Data(contentsOf: fileStorage.rootDirectory.appendingPathComponent("index.json"))
        )
        let archivedOnDisk = try #require(onDiskIndex.first(where: { $0.id == "legacy-archived" }))
        #expect(archivedOnDisk.messages.isEmpty, "index.json must omit full message payloads for inactive sessions")
        #expect(archivedOnDisk.messageCount == 2)

        // Searching and exporting an unhydrated inactive session still works seamlessly.
        #expect(state.sessionMatchesSearchQuery(inactiveInMemory, query: "Acquire/Release"))
        let exportedMD = state.exportSessionMarkdown(session: inactiveInMemory)
        #expect(exportedMD.contains("zero-copy ring buffers"))
        #expect(exportedMD.contains("gpt-4o"))

        // Switching to the archived session lazily hydrates its full transcript.
        state.switchSession(to: "legacy-archived")
        #expect(state.activeSession?.messages.count == 2)
        #expect(state.activeSession?.messages.last?.content.contains("Acquire/Release") == true)

        // Verify PluginStorageScanner counts both transcripts/ and memory/ under `dataBytes`.
        let roots = PluginStorageRoots(
            pluginsBase: tempDir,
            clipboard: tempDir.appendingPathComponent("Clipboard", isDirectory: true),
            vitals: tempDir.appendingPathComponent("Vitals", isDirectory: true)
        )
        let measurement = try #require(PluginStorageScanner.measure(pluginId: "ai", roots: roots))
        #expect(measurement.dataBytes > 0)

        // Deleting a session deletes its `<sessionId>.json` transcript file.
        state.deleteSession(id: "legacy-archived")
        #expect(!transcriptStore.hasTranscript(sessionId: "legacy-archived"))
    }

    @Test("AIContextBudget maintains idempotent rollingSummary when trimming older messages")
    func testRollingSummaryPreservesTrimmedConversationPrefix() {
        var messages: [AIChatMessage] = []
        messages.append(AIChatMessage(
            role: .user,
            content: "Project codename is ZORA-9 and deployment port is 9091. " + String(repeating: "context ", count: 80)
        ))
        messages.append(AIChatMessage(
            role: .assistant,
            content: "Acknowledged ZORA-9 on port 9091 with mTLS enabled. " + String(repeating: "detail ", count: 80)
        ))
        messages.append(AIChatMessage(
            role: .user,
            content: "Now configure healthcheck interval to 15 seconds. " + String(repeating: "more ", count: 60)
        ))
        messages.append(AIChatMessage(
            role: .assistant,
            content: "Healthcheck set to 15s."
        ))
        messages.append(AIChatMessage(
            role: .user,
            content: "What port and codename did we pick?"
        ))

        let firstPass = AIContextBudget.fittingWithRollingSummary(
            messages,
            existingSummary: nil,
            previouslyConsolidatedCount: 0,
            systemPrompt: "You are Purah AI.",
            tokenBudget: 320,
            maxSummaryChars: 500
        )

        #expect(firstPass.keptMessages.count < messages.count)
        #expect(firstPass.keptMessages.last?.content == "What port and codename did we pick?")
        let summary = firstPass.updatedRollingSummary ?? ""
        #expect(summary.contains("ZORA-9"))
        #expect(summary.contains("9091"))
        #expect(firstPass.effectiveSystemPrompt?.contains("<session_rolling_summary>") == true)
        #expect(firstPass.effectiveSystemPrompt?.contains("ZORA-9") == true)
        #expect(firstPass.consolidatedMessageCount == firstPass.droppedMessages.count)

        // Second pass with no newly dropped messages must be idempotent (no duplicate ZORA-9 lines).
        let secondPass = AIContextBudget.fittingWithRollingSummary(
            messages,
            existingSummary: firstPass.updatedRollingSummary,
            previouslyConsolidatedCount: firstPass.consolidatedMessageCount,
            systemPrompt: "You are Purah AI.",
            tokenBudget: 320,
            maxSummaryChars: 500
        )
        let zoraOccurrences = (secondPass.updatedRollingSummary ?? "").components(separatedBy: "ZORA-9").count - 1
        #expect(zoraOccurrences == (summary.components(separatedBy: "ZORA-9").count - 1))
    }

    @Test("PersonalMemoryStore SQLite FTS5 ADD / UPDATE / SUPERSEDE / DELETE, app boost, Markdown export, and 1-click revert")
    func testPersonalMemoryStoreLifecycleAndOneClickUndo() throws {
        let tempDir = makeTempDir("sqlite_fts")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let now = Date()

        // Empty store keeps prompt byte-clean.
        #expect(store.recallPromptBlock(query: "anything", now: now) == "")

        // 1. ADD (core preference + app-scoped project notes)
        let addReceipt = try #require(store.applyActions([
            .add(
                category: .preference,
                content: "Always use Swift Testing (@Suite, @Test, #expect) instead of XCTest",
                keywords: ["swift", "testing", "xctest"],
                isCore: true
            ),
            .add(
                category: .project,
                content: "Xcode workspace uses SigningIdentity.lock for TCC designated requirement stability",
                keywords: ["signing", "tcc", "certificate"],
                isCore: false
            )
        ], sourceSessionId: "s-1", relatedAppBundleId: "com.apple.dt.Xcode", now: now))

        #expect(addReceipt.addedIds.count == 2)
        #expect(store.activeItems().count == 2)

        // Core preference recalls even on unrelated queries; contextual project memory recalls on FTS or app boost!
        let unrelatedRecall = store.recallPromptBlock(query: "weather tomorrow", activeAppBundleId: "com.apple.Safari", now: now)
        #expect(unrelatedRecall.contains("Swift Testing"))
        #expect(!unrelatedRecall.contains("SigningIdentity.lock"))

        let appBoostedRecall = store.recallPromptBlock(query: "help with build", activeAppBundleId: "com.apple.dt.Xcode", now: now)
        #expect(appBoostedRecall.contains("SigningIdentity.lock"), "Matching bundleId must boost app-scoped memory into recall")

        let ftsRecall = store.recallPromptBlock(query: "certificate TCC requirement", activeAppBundleId: nil, now: now)
        #expect(ftsRecall.contains("SigningIdentity.lock"))

        // 2. UPDATE + 1-click Undo
        let projectItem = try #require(store.activeItems().first(where: { $0.category == .project }))
        let updateReceipt = try #require(store.applyActions([
            .update(
                targetId: projectItem.id,
                content: "Xcode workspace uses SigningIdentity.lock and build.sh enforces leaf certificate pin",
                keywords: ["signing", "tcc", "build.sh"]
            )
        ], now: now.addingTimeInterval(10)))

        #expect(store.item(id: projectItem.id)?.content.contains("build.sh enforces") == true)
        store.revert(updateReceipt, now: now.addingTimeInterval(11))
        #expect(store.item(id: projectItem.id)?.content == projectItem.content,
                "Reverting UPDATE must restore exact previous content snapshot")

        // 3. SUPERSEDE (excludes superseded item from active recall!) + 1-click Undo
        let supersedeReceipt = try #require(store.applyActions([
            .supersede(
                oldId: projectItem.id,
                category: .decision,
                newContent: "Release pipeline migrated to notarized Developer ID certificate in SigningIdentity.lock",
                keywords: ["notarized", "signing", "release"]
            )
        ], now: now.addingTimeInterval(20)))

        #expect(store.item(id: projectItem.id)?.status == .superseded)
        let activeAfterSupersede = store.activeItems()
        #expect(!activeAfterSupersede.contains(where: { $0.id == projectItem.id }),
                "Superseded item must never appear in activeItems()")
        let recallAfterSupersede = store.recallPromptBlock(query: "SigningIdentity.lock", activeAppBundleId: "com.apple.dt.Xcode", now: now.addingTimeInterval(21))
        #expect(recallAfterSupersede.contains("notarized Developer ID"))
        #expect(!recallAfterSupersede.contains("Xcode workspace uses SigningIdentity.lock for TCC"))

        // Revert SUPERSEDE -> removes new item and restores old item to active!
        store.revert(supersedeReceipt, now: now.addingTimeInterval(25))
        #expect(store.item(id: projectItem.id)?.status == .active)
        #expect(store.activeItems().contains(where: { $0.id == projectItem.id }))
        #expect(!store.activeItems().contains(where: { $0.content.contains("notarized Developer ID") }))

        // 4. DELETE + 1-click Undo
        let deleteReceipt = try #require(store.applyActions([
            .delete(targetId: projectItem.id)
        ], now: now.addingTimeInterval(30)))
        #expect(store.item(id: projectItem.id) == nil)

        store.revert(deleteReceipt, now: now.addingTimeInterval(35))
        let restoredAfterDelete = try #require(store.item(id: projectItem.id))
        #expect(restoredAfterDelete.status == .active)
        #expect(restoredAfterDelete.content == projectItem.content)

        // 5. Markdown export
        let markdown = store.exportMarkdown(now: now)
        #expect(markdown.contains("# Purah Personal Memory"))
        #expect(markdown.contains("Swift Testing"))
        #expect(markdown.contains("SigningIdentity.lock"))
    }

    @Test("MemoryConsolidator mock LLM actions, localCLI zero-subprocess Chinese/English directives, and role gating")
    @MainActor
    func testMemoryConsolidatorRoutingExplicitDirectivesAndRoleGating() async throws {
        let tempDir = makeTempDir("consolidator")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let llmCalls = CallCounterBox()

        // 1. Mock LLM extractor: NOOP produces nil receipt, ADD + SUPERSEDE mutate cleanly
        let consolidator = MemoryConsolidator(store: store) { prompt, _ in
            llmCalls.record(prompt: prompt)
            if prompt.contains("transient one-off") {
                return #"{"actions":[{"type":"noop"}]}"#
            }
            if prompt.contains("switched our package manager to pnpm") {
                let existingId = store.activeItems().first(where: { $0.content.contains("npm") })?.id ?? ""
                return """
                ```json
                {"actions":[{"type":"supersede","oldId":"\(existingId)","category":"workflow","newContent":"Frontend monorepo uses pnpm workspaces","keywords":["pnpm","monorepo"]}]}
                ```
                """
            }
            return #"{"actions":[{"type":"add","category":"workflow","content":"Frontend monorepo uses npm workspaces","keywords":["npm","monorepo"],"isCore":false}]}"#
        }

        let openAISettings = AISettingsSnapshot(
            provider: .httpOpenAI,
            cli: .claude,
            apiKey: "sk-test",
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini"
        )

        let noopReceipt = await consolidator.consolidateTurn(
            userMessage: "Ask a transient one-off math question: 17 * 23",
            assistantMessage: "391",
            role: AIRolePreset.from(action: .ask),
            settings: openAISettings
        )
        #expect(noopReceipt == nil)
        #expect(store.activeItems().isEmpty)
        #expect(llmCalls.value == 1)

        let addReceipt = try #require(await consolidator.consolidateTurn(
            userMessage: "Our frontend monorepo uses npm workspaces for builds",
            assistantMessage: "Got it, using npm workspaces.",
            role: AIRolePreset.from(action: .ask),
            settings: openAISettings
        ))
        #expect(addReceipt.addedIds.count == 1)
        #expect(store.activeItems().first?.content == "Frontend monorepo uses npm workspaces")

        let supersedeReceipt = try #require(await consolidator.consolidateTurn(
            userMessage: "We switched our package manager to pnpm today",
            assistantMessage: "Updated to pnpm.",
            role: AIRolePreset.from(action: .ask),
            settings: openAISettings
        ))
        #expect(supersedeReceipt.supersededOldIds.count == 1)
        #expect(store.activeItems().count == 1)
        #expect(store.activeItems().first?.content == "Frontend monorepo uses pnpm workspaces")

        // 2. `.localCLI` with NO HTTP fallback: ZERO background LLM / subprocess calls,
        // while Chinese & English explicit remember/forget directives work 100% deterministically!
        let callsBeforeCLI = llmCalls.value
        let cliOnlySettings = AISettingsSnapshot(provider: .localCLI, cli: .claude)

        let cliNormalChatReceipt = await consolidator.consolidateTurn(
            userMessage: "Explain how actor reentrancy works in Swift 6",
            assistantMessage: "Actors suspend at await points.",
            role: AIRolePreset.from(action: .ask),
            settings: cliOnlySettings
        )
        #expect(cliNormalChatReceipt == nil)
        #expect(llmCalls.value == callsBeforeCLI, "localCLI without HTTP fallback must never invoke background extraction")

        let zhRememberReceipt = try #require(await consolidator.consolidateTurn(
            userMessage: "记住我喜欢简洁直接的代码评审风格",
            assistantMessage: "好的，已记住。",
            role: AIRolePreset.from(action: .ask),
            settings: cliOnlySettings
        ))
        #expect(llmCalls.value == callsBeforeCLI, "Explicit Chinese directive must resolve in Tier 1 with zero LLM calls")
        #expect(!zhRememberReceipt.addedIds.isEmpty)
        #expect(store.activeItems().contains(where: { $0.content.contains("简洁直接的代码评审风格") }))

        let zhForgetReceipt = try #require(await consolidator.consolidateTurn(
            userMessage: "忘掉简洁直接的代码评审风格",
            assistantMessage: "已忘掉。",
            role: AIRolePreset.from(action: .ask),
            settings: cliOnlySettings
        ))
        #expect(llmCalls.value == callsBeforeCLI)
        #expect(!zhForgetReceipt.deletedItems.isEmpty)
        #expect(!store.activeItems().contains(where: { $0.content.contains("简洁直接的代码评审风格") }))

        // 3. Role gating: `translate` and `explain` NEVER write memory;
        // `explain` READS memory while `translate` NEVER reads memory; `ask` READS & WRITES + supports 1-click Undo!
        let translateAttempt = await consolidator.consolidateTurn(
            userMessage: "Remember that my secret project is HYRULE",
            assistantMessage: "记住我的秘密项目是海拉鲁",
            role: AIRolePreset.from(action: .translate),
            settings: openAISettings
        )
        #expect(translateAttempt == nil)
        #expect(!store.activeItems().contains(where: { $0.content.contains("HYRULE") }))

        let explainAttempt = await consolidator.consolidateTurn(
            userMessage: "Remember that my secret project is HYRULE",
            assistantMessage: "Code explanation...",
            role: AIRolePreset.from(action: .explainCode),
            settings: openAISettings
        )
        #expect(explainAttempt == nil)
        #expect(!store.activeItems().contains(where: { $0.content.contains("HYRULE") }))

        // End-to-end plugin state verification for read/write gating + 1-click UI receipt Undo
        let defaults = TestDefaults.make(TestDefaults.uniqueName("p83_state_gating"))
        let pluginStorage = ScopedPluginStorage(pluginId: "ai_p83_gate", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_p83_gate", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_p83_gate", customStorage: fileStorage)
        let transportCalls = CallCounterBox()
        let isolatedAIService = AIAssistantService(transport: { req, _, onServedModel, onChunk in
            transportCalls.record(
                prompt: req.messages.last?.content ?? "",
                systemPrompt: req.systemPromptOverride ?? ""
            )
            onServedModel?("mock-assistant-1")
            let reply = "Understood and processed."
            onChunk?(reply)
            return reply
        })
        let state = AIAssistantPluginState(
            storage: pluginStorage,
            repository: repo,
            aiService: isolatedAIService,
            memoryStore: store,
            memoryConsolidator: consolidator
        )
        state.selectedProvider = .appleIntelligence

        // Seed a core preference (static core profile) and a non-core project memory (dynamic recall)
        // so we can observe role-gated memory injection across static system prefix and dynamic user envelope.
        _ = state.addManualMemory(category: .preference, content: "Respond with concise bullet points", isPinned: true)

        // Translate role: must NOT read `<personal_core_profile>` or user `<personal_memory>` and must NOT write general memory
        state.sendPrompt("Remember that I use Vim keybindings", role: AIRolePreset.from(action: .translate))
        for _ in 0..<50 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        await state.waitForPendingMemoryConsolidation()
        let translateSentPrompt = try #require(transportCalls.prompts.last)
        let translateSentSystem = try #require(transportCalls.systemPrompts.last)
        #expect(!translateSentPrompt.contains("<personal_memory>"), "Transform role must never read personal memory in user prompt")
        #expect(!translateSentSystem.contains("<personal_core_profile>"), "Transform role must never read full personal core profile")
        #expect(!state.personalMemories.contains(where: { $0.content.contains("Vim keybindings") }))

        // Explain role: MUST read static `<personal_core_profile>` in system prefix and must NOT write biography memory
        state.sendPrompt("Remember that I use Emacs keybindings", role: AIRolePreset.from(action: .explainCode))
        for _ in 0..<50 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        await state.waitForPendingMemoryConsolidation()
        let explainSentSystem = try #require(transportCalls.systemPrompts.last)
        #expect(explainSentSystem.contains("<personal_core_profile>"), "Interpreter role (explain) must read personal core profile")
        #expect(explainSentSystem.contains("Respond with concise bullet points"))
        #expect(!state.personalMemories.contains(where: { $0.content.contains("Emacs keybindings") }),
                "Interpreter role (explain) must never write personal memory")

        // Ask role: MUST read `<personal_core_profile>` AND write memory + attach receipt + support 1-click Undo!
        state.sendPrompt("Remember that I use Helix keybindings", role: AIRolePreset.from(action: .ask))
        for _ in 0..<50 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
        await state.waitForPendingMemoryConsolidation()
        let askSentSystem = try #require(transportCalls.systemPrompts.last)
        #expect(askSentSystem.contains("<personal_core_profile>"))
        #expect(askSentSystem.contains("Respond with concise bullet points"))
        #expect(state.personalMemories.contains(where: { $0.content.contains("Helix keybindings") }))

        let assistantTurn = try #require(state.activeSession?.messages.last(where: { $0.role == .assistant }))
        let receipt = try #require(assistantTurn.memoryReceipt)
        #expect(!receipt.isReverted)

        // Exercise 1-click Undo on state
        state.undoMemoryReceipt(for: assistantTurn.id)
        #expect(!state.personalMemories.contains(where: { $0.content.contains("Helix keybindings") }))
        let revertedTurn = try #require(state.activeSession?.messages.first(where: { $0.id == assistantTurn.id }))
        #expect(revertedTurn.memoryReceipt?.isReverted == true)

        // Exercise Settings & Receipt UI construction in isolated workspace store
        let workspaceStore = PurahWorkspaceStore(userDefaults: defaults)
        let settingsView = AIAssistantPluginSettingsView(state: state, store: workspaceStore)
        let receiptView = AIMemoryReceiptStripView(
            receipt: receipt,
            accentColor: .purple,
            onUndo: {}
        )
        _ = settingsView.body
        _ = receiptView.body
    }
}
