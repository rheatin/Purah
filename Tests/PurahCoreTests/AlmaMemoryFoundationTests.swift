// Tests/PurahCoreTests/AlmaMemoryFoundationTests.swift
import Testing
import Foundation
import SQLite3
@testable import PurahCore
@testable import PurahUI

private final class LockedTestCapture<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ initial: T) {
        self.storage = initial
    }

    func get() -> T {
        lock.withLock { storage }
    }

    func mutate(_ block: (inout T) -> Void) {
        lock.withLock { block(&storage) }
    }
}

@Suite("Wave A · Alma Memory Foundation (Durability, Recall Count, Soft Archive, Incognito & Anti-Hallucination)", .serialized)
struct AlmaMemoryFoundationTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_alma_waveA_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @MainActor
    private func waitForStreamingIdle(_ state: AIAssistantPluginState) async throws {
        for _ in 0..<100 where state.isStreaming {
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    // MARK: - 1. Fresh + Pre-Existing SQLite Migration, Durability, ExpiresAt & Recall Count

    @Test("SQLite migration upgrades pre-existing DB and fresh DB persists durability, expiresAt, and increments recallCount")
    func testSQLiteMigrationDurabilityExpiresAtAndRecallCount() throws {
        // Part A: Pre-existing Phase 9 database WITHOUT durability, expires_at, recall_count, or memory_archive.
        let legacyDir = try makeTempDir("legacy_migration")
        defer { try? FileManager.default.removeItem(at: legacyDir) }

        let legacyDBURL = legacyDir.appendingPathComponent("personal_memory.sqlite3")
        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(legacyDBURL.path, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        guard let rawDB else {
            Issue.record("Failed to open raw SQLite database for migration test")
            return
        }

        let phase9Schema = """
        CREATE TABLE memories (
            id TEXT PRIMARY KEY,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            keywords_json TEXT NOT NULL,
            keywords_text TEXT NOT NULL,
            namespace TEXT NOT NULL DEFAULT 'global',
            memory_type TEXT NOT NULL DEFAULT 'semantic',
            related_app_bundle_id TEXT,
            source_session_id TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            salience INTEGER NOT NULL DEFAULT 2,
            status TEXT NOT NULL DEFAULT 'active',
            superseded_by_id TEXT,
            previous_content_snapshot TEXT,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_recalled_at REAL
        );
        INSERT INTO memories VALUES (
            'pre-waveA-1', 'project', 'Purah edge rail stays 8pt wide', '["purah","rail"]',
            'Purah edge rail stays 8pt wide purah rail', 'global', 'semantic',
            NULL, 'sess-legacy', 0, 3, 'active', NULL, NULL, 1750000000, 1750000100, NULL
        );
        """
        #expect(sqlite3_exec(rawDB, phase9Schema, nil, nil, nil) == SQLITE_OK)
        sqlite3_close_v2(rawDB)

        // Open twice to prove migration is idempotent.
        let migratedStore1 = PersonalMemoryStore(directoryURL: legacyDir)
        let migratedItem1 = try #require(migratedStore1.item(id: "pre-waveA-1"))
        #expect(migratedItem1.durability == .permanent)
        #expect(migratedItem1.expiresAt == nil)
        #expect(migratedItem1.recallCount == 0)
        #expect(migratedStore1.archivedItems().isEmpty)

        let migratedStore2 = PersonalMemoryStore(directoryURL: legacyDir)
        let migratedItem2 = try #require(migratedStore2.item(id: "pre-waveA-1"))
        #expect(migratedItem2.durability == .permanent)
        #expect(migratedItem2.recallCount == 0)

        // Part B: Fresh DB persists temporary durability, expiresAt, and increments recallCount on recallStructured(markRecalled: true).
        let freshDir = try makeTempDir("fresh_durability")
        defer { try? FileManager.default.removeItem(at: freshDir) }

        let store = PersonalMemoryStore(directoryURL: freshDir)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let expiry = now.addingTimeInterval(7 * 86_400)

        let tempItem = try #require(store.addManual(
            category: .project,
            content: "Preparing Q4 Tokyo summit demo for Envoy gateway",
            keywords: ["tokyo", "summit", "envoy"],
            durability: .temporary,
            expiresAt: expiry,
            now: now
        ))
        #expect(tempItem.durability == .temporary)
        #expect(tempItem.expiresAt == expiry)
        #expect(tempItem.recallCount == 0)

        // Re-open fresh store to verify disk persistence of new columns.
        let reopened = PersonalMemoryStore(directoryURL: freshDir)
        let persisted = try #require(reopened.item(id: tempItem.id))
        #expect(persisted.durability == .temporary)
        #expect(abs((persisted.expiresAt?.timeIntervalSince1970 ?? 0) - expiry.timeIntervalSince1970) < 0.001)
        #expect(persisted.recallCount == 0)

        // markRecalled: false must NOT increment recallCount.
        _ = reopened.recallStructured(query: "Tokyo summit Envoy", markRecalled: false, now: now.addingTimeInterval(60))
        #expect(reopened.item(id: tempItem.id)?.recallCount == 0)

        // markRecalled: true increments recallCount twice across two recalls.
        let r1 = reopened.recallStructured(query: "Tokyo summit Envoy", markRecalled: true, now: now.addingTimeInterval(120))
        #expect(r1.semanticFacts.first(where: { $0.id == tempItem.id })?.recallCount == 1)
        #expect(reopened.item(id: tempItem.id)?.recallCount == 1)
        #expect(reopened.item(id: tempItem.id)?.lastRecalledAt != nil)

        let r2 = reopened.recallStructured(query: "Tokyo summit Envoy", markRecalled: true, now: now.addingTimeInterval(240))
        #expect(r2.semanticFacts.first(where: { $0.id == tempItem.id })?.recallCount == 2)
        #expect(reopened.item(id: tempItem.id)?.recallCount == 2)

        // Update durability via updateContent.
        let updated = try #require(reopened.updateContent(
            id: tempItem.id,
            content: "Tokyo summit Envoy demo is now permanent reference architecture",
            durability: .permanent,
            now: now.addingTimeInterval(300)
        ))
        #expect(updated.durability == .permanent)
        #expect(updated.expiresAt == nil)
        #expect(reopened.item(id: tempItem.id)?.durability == .permanent)
        #expect(reopened.item(id: tempItem.id)?.recallCount == 2)
    }

    // MARK: - 2. Soft-Archive Round-Trip & 30-Day Retention Purge

    @Test("Soft archive moves item out of memories + FTS, restores cleanly, and purges expired archives")
    func testSoftArchiveRestoreAndPurgeExpiredArchives() throws {
        let tempDir = try makeTempDir("soft_archive")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let itemA = try #require(store.addManual(
            category: .decision,
            content: "Standardized telemetry exporter on OpenTelemetry OTLP gRPC",
            keywords: ["opentelemetry", "otlp", "grpc"],
            namespace: PersonalMemoryNamespace.app("com.apple.dt.Xcode"),
            durability: .temporary,
            now: t0
        ))
        let itemB = try #require(store.addManual(
            category: .project,
            content: "Legacy statsd collector scheduled for retirement",
            keywords: ["statsd", "collector"],
            now: t0
        ))

        // Archive itemA at t0 + 10 days (recent) and itemB at t0 - 35 days (expired relative to t0).
        let archivedOld = try #require(store.archiveMemory(
            id: itemB.id,
            reason: "stale_decay",
            mergedIntoId: itemA.id,
            now: t0.addingTimeInterval(-35 * 86_400)
        ))
        let archivedRecent = try #require(store.archiveMemory(
            id: itemA.id,
            reason: "user_delete",
            now: t0.addingTimeInterval(-5 * 86_400)
        ))

        // Active table & FTS recall must no longer see archived items.
        #expect(store.item(id: itemA.id) == nil)
        #expect(store.item(id: itemB.id) == nil)
        #expect(store.activeItems().isEmpty)
        #expect(store.recallStructured(query: "OpenTelemetry OTLP gRPC", markRecalled: false, now: t0).isEmpty)

        // archivedItems() returns newest archived first.
        let archives = store.archivedItems()
        #expect(archives.count == 2)
        #expect(archives[0].id == archivedRecent.id)
        #expect(archives[0].originalId == itemA.id)
        #expect(archives[0].archivedReason == "user_delete")
        #expect(archives[0].durability == .temporary)
        #expect(archives[0].namespace == PersonalMemoryNamespace.app("com.apple.dt.Xcode"))
        #expect(archives[1].id == archivedOld.id)
        #expect(archives[1].mergedIntoId == itemA.id)

        // Restore archivedRecent -> reappears in memories + FTS and disappears from memory_archive.
        let restored = try #require(store.restoreArchivedMemory(archiveId: archivedRecent.id, now: t0))
        #expect(restored.id == itemA.id)
        #expect(restored.content == itemA.content)
        #expect(restored.durability == .temporary)
        #expect(restored.namespace == PersonalMemoryNamespace.app("com.apple.dt.Xcode"))
        #expect(store.item(id: itemA.id)?.content == itemA.content)
        #expect(store.archivedItems().count == 1)

        let recalledAfterRestore = store.recallStructured(query: "OpenTelemetry OTLP gRPC", markRecalled: false, now: t0)
        #expect(recalledAfterRestore.semanticFacts.contains(where: { $0.id == itemA.id }))

        // Purge archives older than 30 days removes archivedOld (35 days old).
        let purgedCount = store.purgeExpiredArchives(retentionDays: 30, now: t0)
        #expect(purgedCount == 1)
        #expect(store.archivedItems().isEmpty)

        // Second purge is a safe no-op.
        #expect(store.purgeExpiredArchives(retentionDays: 30, now: t0) == 0)
    }

    @Test("Manual Recycle Bin purge deletes individual or all archived rows without touching active memories or digests")
    @MainActor
    func testManualPurgeArchivedMemoryAndEmptyBin() throws {
        let tempDir = try makeTempDir("manual_archive_purge")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("alma_manual_archive_purge")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_alma_manual_purge", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_alma_manual_purge", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_alma_manual_purge", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let secrets = InMemorySecretStore()

        // Empty store edge cases before any DB rows exist.
        #expect(memoryStore.purgeArchivedMemory(archiveId: "missing-id") == false)
        #expect(memoryStore.purgeAllArchivedMemories() == 0)

        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // Seed active memories, an episodic digest, and 3 memories to be archived.
        let activeKeep = try #require(memoryStore.addManual(
            category: .profile,
            content: "Prefers concise Swift 6 APIs with strict concurrency",
            keywords: ["swift", "concurrency"],
            isPinned: true,
            now: t0
        ))
        let toArchive1 = try #require(memoryStore.addManual(
            category: .project,
            content: "Archived memory item one",
            keywords: ["archived", "one"],
            now: t0
        ))
        let toArchive2 = try #require(memoryStore.addManual(
            category: .workflow,
            content: "Archived memory item two",
            keywords: ["archived", "two"],
            now: t0
        ))
        let toArchive3 = try #require(memoryStore.addManual(
            category: .decision,
            content: "Archived memory item three",
            keywords: ["archived", "three"],
            now: t0
        ))

        let digest = AISessionEpisodicDigest(
            id: "digest-keep-1",
            title: "Architecture review chapter",
            summary: "Confirmed SQLite WAL schema and archive purge isolation.",
            keywords: ["sqlite", "wal", "archive"],
            turnCount: 4,
            createdAt: t0,
            updatedAt: t0
        )
        memoryStore.saveEpisodicDigest(digest)

        let arch1 = try #require(memoryStore.archiveMemory(id: toArchive1.id, reason: "user_delete", now: t0.addingTimeInterval(10)))
        let arch2 = try #require(memoryStore.archiveMemory(id: toArchive2.id, reason: "exact_dup", now: t0.addingTimeInterval(20)))
        let arch3 = try #require(memoryStore.archiveMemory(id: toArchive3.id, reason: "expired", now: t0.addingTimeInterval(30)))

        #expect(memoryStore.activeItems().map(\.id) == [activeKeep.id])
        #expect(memoryStore.episodicDigests().map(\.id) == [digest.id])
        #expect(memoryStore.archivedItems().count == 3)

        // Direct store-level per-item purge.
        #expect(memoryStore.purgeArchivedMemory(archiveId: "nonexistent-archive-id") == false)
        #expect(memoryStore.archivedItems().count == 3)

        #expect(memoryStore.purgeArchivedMemory(archiveId: arch1.id) == true)
        #expect(memoryStore.purgeArchivedMemory(archiveId: arch1.id) == false)
        #expect(Set(memoryStore.archivedItems().map(\.id)) == Set([arch2.id, arch3.id]))

        // Active memory and episodic digest remain intact.
        #expect(memoryStore.activeItems().map(\.id) == [activeKeep.id])
        #expect(memoryStore.episodicDigests().map(\.id) == [digest.id])

        // Plugin state integration: per-item purge and Empty Bin refresh snapshot cleanly.
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secrets,
            aiService: AIAssistantService(),
            memoryStore: memoryStore,
            transcriptStore: transcriptStore
        )
        #expect(state.archivedPersonalMemories.count == 2)
        #expect(state.personalMemories.map(\.id) == [activeKeep.id])
        #expect(state.episodicDigests.map(\.id) == [digest.id])

        // Purge one more via state, then purge all remaining.
        #expect(state.purgeArchivedMemory(archiveId: arch2.id) == true)
        #expect(state.archivedPersonalMemories.map(\.id) == [arch3.id])

        // Add another archived item via state.deletePersonalMemory to verify bulk purge > 1 row.
        let extra = try #require(state.addManualMemory(category: .project, content: "Temporary throwaway note"))
        state.deletePersonalMemory(id: extra.id)
        #expect(state.archivedPersonalMemories.count == 2)

        let purgedAll = state.purgeAllArchivedMemories()
        #expect(purgedAll == 2)
        #expect(state.archivedPersonalMemories.isEmpty)
        #expect(memoryStore.archivedItems().isEmpty)

        // Second Empty Bin is a clean no-op returning 0.
        #expect(state.purgeAllArchivedMemories() == 0)

        // Active memories and episodic digests are completely untouched after Empty Bin.
        #expect(state.personalMemories.map(\.id) == [activeKeep.id])
        #expect(memoryStore.activeItems().map(\.id) == [activeKeep.id])
        #expect(state.episodicDigests.map(\.id) == [digest.id])
        #expect(memoryStore.episodicDigests().map(\.id) == [digest.id])
    }

    // MARK: - 3. dynamicRecallBlock & recallPromptBlock Temporal Formatting + Anti-Hallucination Footer

    @Test("dynamicRecallBlock renders (temporary) + yyyy-MM-dd date stamp and anti-hallucination purah_search_workspace footer")
    func testDynamicRecallBlockTemporalAnnotationAndAntiHallucinationFooter() throws {
        let tempDir = try makeTempDir("recall_format")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        // 2026-03-15 00:00:00 UTC
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let march15 = try #require(cal.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 12)))

        // Empty store must return empty string (no dangling footer).
        #expect(store.dynamicRecallBlock(query: "anything", now: march15) == "")
        #expect(store.recallPromptBlock(query: "anything", now: march15) == "")

        _ = store.addManual(
            category: .profile,
            content: "macOS systems engineer",
            isPinned: true,
            durability: .permanent,
            now: march15
        )
        _ = store.addManual(
            category: .project,
            content: "Migrating Purah memory store to Alma durability model",
            keywords: ["alma", "durability", "memory"],
            durability: .temporary,
            expiresAt: march15.addingTimeInterval(14 * 86_400),
            now: march15
        )
        _ = store.addManual(
            category: .decision,
            content: "Core storage uses SQLite WAL with FTS5 unicode61",
            keywords: ["sqlite", "wal", "fts5"],
            durability: .permanent,
            now: march15
        )

        // staticCoreProfileBlock stays timestamp-free and footer-free for KV-cache determinism.
        let staticBlock = store.staticCoreProfileBlock()
        #expect(staticBlock.contains("macOS systems engineer"))
        #expect(!staticBlock.contains("2026-03-15"))
        #expect(!staticBlock.contains("purah_search_workspace"))

        // dynamicRecallBlock renders (temporary) + yyyy-MM-dd date stamp + anti-hallucination footer.
        let dynamicBlock = store.dynamicRecallBlock(
            query: "Alma durability SQLite WAL",
            now: march15.addingTimeInterval(2 * 86_400)
        )
        #expect(dynamicBlock.hasPrefix("<personal_memory>"))
        #expect(dynamicBlock.hasSuffix("</personal_memory>"))
        #expect(dynamicBlock.contains("(temporary)"))
        #expect(dynamicBlock.contains("2026-03-15"))
        #expect(dynamicBlock.contains("Migrating Purah memory store to Alma durability model"))
        #expect(dynamicBlock.contains("Core storage uses SQLite WAL with FTS5 unicode61"))
        #expect(dynamicBlock.contains(#"purah_search_workspace(source: "memory", query: ...)"#))
        #expect(dynamicBlock.contains("NOT your complete memory"))

        // recallPromptBlock also includes temporal metadata and the anti-hallucination footer.
        let fullRecall = store.recallPromptBlock(
            query: "Alma durability",
            now: march15.addingTimeInterval(2 * 86_400)
        )
        #expect(fullRecall.contains("(temporary)"))
        #expect(fullRecall.contains("2026-03-15"))
        #expect(fullRecall.contains(#"purah_search_workspace(source: "memory", query: ...)"#))
    }

    // MARK: - 4. MemoryConsolidator Durability Extraction & Strict Chinese Language Lock

    @Test("MemoryConsolidator parses durability: temporary + expiresInDays: 14 and preserves Chinese content")
    func testMemoryConsolidatorTemporaryDurabilityAndChineseLanguageLock() async throws {
        let tempDir = try makeTempDir("consolidator_durability")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let capturedSystemPrompts = LockedTestCapture<[String]>([])

        let consolidator = MemoryConsolidator(store: store, llmExtractor: { _, systemPrompt in
            capturedSystemPrompts.mutate { $0.append(systemPrompt) }
            return """
            {"actions":[
              {
                "type": "add",
                "category": "project",
                "content": "正在推进 Purah 的 Alma 长期记忆演进计划，预计两周内完成 Wave A",
                "keywords": ["Purah", "Alma", "长期记忆", "Wave A"],
                "isCore": false,
                "durability": "temporary",
                "expiresInDays": 14
              }
            ]}
            """
        })

        let settings = AISettingsSnapshot(
            provider: .httpOpenAI,
            cli: .claude,
            apiKey: "sk-alma-test",
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini"
        )
        let now = Date(timeIntervalSince1970: 1_765_000_000)

        let receipt = try #require(await consolidator.consolidateTurn(
            userMessage: "最近两周我在推进 Purah 的 Alma 长期记忆演进计划，准备先完成 Wave A。",
            assistantMessage: "好的，我们可以按模块推进 Wave A。",
            role: AIRolePreset.from(action: .ask),
            settings: settings,
            now: now
        ))

        #expect(receipt.addedIds.count == 1)
        let stored = try #require(store.item(id: receipt.addedIds[0]))
        #expect(stored.durability == .temporary)
        let expectedExpiry = now.addingTimeInterval(14 * 86_400)
        #expect(abs((stored.expiresAt?.timeIntervalSince1970 ?? 0) - expectedExpiry.timeIntervalSince1970) < 0.001)
        #expect(stored.content == "正在推进 Purah 的 Alma 长期记忆演进计划，预计两周内完成 Wave A")
        #expect(stored.content.contains("长期记忆"))

        let sysPrompt = try #require(capturedSystemPrompts.get().first)
        #expect(sysPrompt.contains("durability"))
        #expect(sysPrompt.contains("expiresInDays"))
        #expect(sysPrompt.contains("EXACT language the user writes in"))
        #expect(sysPrompt.contains("fix a button"))
    }

    // MARK: - 5. AIChatSession.isIncognito Codable + AIAssistantPluginState Incognito & Soft-Archive Flow

    @Test("AIChatSession.isIncognito decodes backward-compatibly and incognito sessions skip memory injection, extraction, resonance & digests")
    @MainActor
    func testIncognitoSessionCodableAndFullMemoryIsolation() async throws {
        // 1. Backward-compatible Codable decode: legacy JSON without `isIncognito` defaults to false.
        let legacySessionJSON = """
        {
          "id": "sess-legacy-codable",
          "title": "Legacy Thread",
          "messages": [],
          "createdAt": 1750000000,
          "updatedAt": 1750000100,
          "isFavorite": false,
          "providerKind": "http_openai",
          "estimatedByteSize": 0
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AIChatSession.self, from: Data(legacySessionJSON.utf8))
        #expect(decodedLegacy.isIncognito == false)

        // Round-trip encode/decode with isIncognito == true.
        var incognitoSession = decodedLegacy
        incognitoSession.isIncognito = true
        let encodedIncognito = try JSONEncoder().encode(incognitoSession)
        let decodedIncognito = try JSONDecoder().decode(AIChatSession.self, from: encodedIncognito)
        #expect(decodedIncognito.isIncognito == true)

        // 2. End-to-end AIAssistantPluginState verification.
        let tempDir = try makeTempDir("incognito_state")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = TestDefaults.uniqueName("alma_waveA_incognito")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storage = ScopedPluginStorage(pluginId: "ai_alma_incognito", defaults: defaults)
        let fileStorage = PurahPluginFileStorage(pluginId: "ai_alma_incognito", customBaseDirectory: tempDir)
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_alma_incognito", customStorage: fileStorage)
        let memoryStore = PersonalMemoryStore(fileStorage: fileStorage)
        let transcriptStore = AISessionTranscriptStore(fileStorage: fileStorage)
        let secrets = InMemorySecretStore()
        secrets.setSecret("sk-alma-incognito", forKey: "ai.openAIAPIKey")

        let extractorCalls = LockedTestCapture<Int>(0)
        let consolidator = MemoryConsolidator(store: memoryStore, llmExtractor: { _, _ in
            extractorCalls.mutate { $0 += 1 }
            return #"{"actions":[{"type":"add","category":"project","content":"Secret incognito project CODENAME-X","keywords":["codename"],"isCore":false}]}"#
        })

        let capturedUserPrompts = LockedTestCapture<[String]>([])
        let capturedSystemPrompts = LockedTestCapture<[String]>([])
        let mockService = AIAssistantService(transport: { req, _, onServed, onChunk in
            capturedUserPrompts.mutate { $0.append(req.messages.last?.content ?? "") }
            capturedSystemPrompts.mutate { $0.append(req.systemPromptOverride ?? "") }
            onServed?("gpt-4o-mini")
            let reply = "Acknowledged privately."
            onChunk?(reply)
            return reply
        })

        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secrets,
            aiService: mockService,
            memoryStore: memoryStore,
            transcriptStore: transcriptStore,
            memoryConsolidator: consolidator
        )
        state.selectedProvider = .httpOpenAI
        state.openAIAPIKey = "sk-alma-incognito"

        // Seed both a static core profile memory and a dynamic project memory.
        let seededCore = try #require(state.addManualMemory(
            category: .profile,
            content: "Staff Swift systems engineer in Cupertino",
            isPinned: true
        ))
        let seededProject = try #require(state.addManualMemory(
            category: .project,
            content: "Purah uses SigningIdentity.lock for macOS TCC stability",
            isPinned: false
        ))

        // Verify deletePersonalMemory soft-archives instead of hard-deleting, and restore recovers it.
        state.deletePersonalMemory(id: seededProject.id)
        #expect(!state.personalMemories.contains(where: { $0.id == seededProject.id }))
        #expect(state.archivedPersonalMemories.count == 1)
        let archiveId = try #require(state.archivedPersonalMemories.first?.id)
        state.restoreArchivedMemory(archiveId: archiveId)
        #expect(state.personalMemories.contains(where: { $0.id == seededProject.id }))
        #expect(state.archivedPersonalMemories.isEmpty)

        // Toggle current session to Incognito!
        #expect(state.isCurrentSessionIncognito == false)
        state.toggleCurrentSessionIncognito()
        #expect(state.isCurrentSessionIncognito == true)

        // Resonance probes must produce zero matches in incognito mode.
        state.currentInputText = "How does SigningIdentity.lock protect macOS TCC stability?"
        state.refreshResonanceMatches(for: state.currentInputText)
        #expect(state.activeResonanceMatches.isEmpty)
        state.scheduleResonanceProbe(for: state.currentInputText)
        #expect(state.activeResonanceMatches.isEmpty)

        // Send a prompt with explicit remember directive + matching existing memory keywords.
        state.sendPrompt(
            "Remember that my private codename is CODENAME-X and explain SigningIdentity.lock",
            role: AIRolePreset.from(action: .ask)
        )
        try await waitForStreamingIdle(state)
        await state.waitForPendingMemoryConsolidation()

        // 1. Neither <personal_core_profile> nor <personal_memory> was injected!
        let sentSystem = try #require(capturedSystemPrompts.get().last)
        let sentPrompt = try #require(capturedUserPrompts.get().last)
        #expect(!sentSystem.contains("<personal_core_profile>"), "Incognito session must never inject core profile")
        #expect(!sentSystem.contains("Cupertino"), "Incognito session must never leak profile content")
        #expect(!sentPrompt.contains("<personal_memory>"), "Incognito session must never inject dynamic recall")
        #expect(!sentPrompt.contains("macOS TCC stability"), "Incognito session must never leak dynamic memory")

        // 2. No memory extraction (neither deterministic explicit directive nor LLM extractor) ran!
        #expect(extractorCalls.get() == 0, "Incognito session must never run background LLM memory extraction")
        #expect(!state.personalMemories.contains(where: { $0.content.contains("CODENAME-X") }),
                "Incognito session must never persist explicit remember directives")
        #expect(state.personalMemories.count == 2)
        #expect(state.personalMemories.contains(where: { $0.id == seededCore.id }))

        // 3. Chapter boundary (startNewTopic) in incognito must NOT save an episodic digest!
        let startedTopic = state.startNewTopic()
        #expect(startedTopic == true)
        await state.waitForPendingMemoryConsolidation()
        #expect(state.episodicDigests.isEmpty, "Incognito session must never distill episodic digests")

        // 4. Turn incognito OFF -> next send DOES inject core profile & dynamic memory normally!
        state.toggleCurrentSessionIncognito()
        #expect(state.isCurrentSessionIncognito == false)

        state.sendPrompt("Explain SigningIdentity.lock TCC stability", role: AIRolePreset.from(action: .ask))
        try await waitForStreamingIdle(state)
        await state.waitForPendingMemoryConsolidation()

        let nonIncognitoSystem = try #require(capturedSystemPrompts.get().last)
        let nonIncognitoPrompt = try #require(capturedUserPrompts.get().last)
        #expect(nonIncognitoSystem.contains("<personal_core_profile>"))
        #expect(nonIncognitoSystem.contains("Cupertino"))
        #expect(nonIncognitoPrompt.contains("<personal_memory>"))
        #expect(nonIncognitoPrompt.contains("SigningIdentity.lock"))
        #expect(nonIncognitoPrompt.contains("purah_search_workspace"))
    }
}
