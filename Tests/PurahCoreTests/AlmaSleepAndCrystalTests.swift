// Tests/PurahCoreTests/AlmaSleepAndCrystalTests.swift
import Testing
import Foundation
@testable import PurahCore

@Suite("Wave B · Alma Sleep-Time Consolidation & Dispersion-First Crystallization", .serialized)
struct AlmaSleepAndCrystalTests {

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_alma_waveB_\(prefix)_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeOpenAISettings() -> AISettingsSnapshot {
        AISettingsSnapshot(
            provider: .httpOpenAI,
            cli: .claude,
            apiKey: "sk-alma-waveb-test",
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini"
        )
    }

    @MainActor
    private func makeMockSSEService(responseContent: String) -> AIAssistantService {
        let escaped = responseContent
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return AIAssistantService(httpDataTransport: { request in
            let sse = """
            data: {"model":"gpt-4o-mini","choices":[{"delta":{"content":"\(escaped)"}}]}

            data: [DONE]

            """
            return (
                Data(sse.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            )
        })
    }

    // MARK: - Sleep Service Test 1: Layer 1A Exact Dedup + Preview Safety + Archive Retention Purge

    @Test("Sleep Layer 1A dedup preserves pinned/permanent survivor, preview mutates zero rows, run archives & purges >30d archives")
    func testSleepLayer1ExactDedupPreviewAndArchivePurge() async throws {
        let tempDir = try makeTempDir("sleep_layer1_dedup")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let now = Date(timeIntervalSince1970: 1_768_000_000)

        // Seed an old archived memory (>30 days old) and a recent archive (5 days old).
        let oldTemp = try #require(store.addManual(
            category: .project,
            content: "Retired legacy build script archive target",
            now: now.addingTimeInterval(-60 * 86_400)
        ))
        _ = try #require(store.archiveMemory(
            id: oldTemp.id,
            reason: "user_delete",
            now: now.addingTimeInterval(-40 * 86_400)
        ))

        let recentTemp = try #require(store.addManual(
            category: .project,
            content: "Recently archived note should survive 30d retention",
            now: now.addingTimeInterval(-10 * 86_400)
        ))
        _ = try #require(store.archiveMemory(
            id: recentTemp.id,
            reason: "user_delete",
            now: now.addingTimeInterval(-5 * 86_400)
        ))

        // Three normalized exact duplicates in the same (namespace, memoryType):
        // survivor should be the pinned permanent item!
        let dupLoser1 = try #require(store.addManual(
            category: .preference,
            content: "Always keep Swift 6 strict concurrency enabled",
            isPinned: false,
            salience: 2,
            durability: .temporary,
            now: now.addingTimeInterval(-3 * 86_400)
        ))
        let dupSurvivor = try #require(store.addManual(
            category: .preference,
            content: "  ALWAYS   keep   Swift 6 strict concurrency enabled!!!  ",
            isPinned: true,
            salience: 4,
            durability: .permanent,
            now: now.addingTimeInterval(-5 * 86_400)
        ))
        let dupLoser2 = try #require(store.addManual(
            category: .preference,
            content: "always keep swift 6 strict concurrency enabled。",
            isPinned: false,
            salience: 3,
            durability: .permanent,
            now: now.addingTimeInterval(-1 * 86_400)
        ))

        // Different namespace must NOT be collapsed with global!
        let differentNS = try #require(store.addManual(
            category: .preference,
            content: "Always keep Swift 6 strict concurrency enabled",
            namespace: PersonalMemoryNamespace.role("coder"),
            isPinned: false,
            now: now
        ))

        let config = MemorySleepConfig(llmEnabled: false)

        // 1. Dry-run preview must detect exact duplicates without mutating store or archives!
        let preview = await MemorySleepService.preview(store: store, config: config, now: now)
        #expect(preview.isDryRun == true)
        #expect(preview.examinedCount == 4)
        #expect(preview.exactDuplicatesArchived == 2)
        #expect(preview.purgedArchivesCount == 0)
        #expect(preview.totalActionsProposed == 2)
        #expect(store.activeItems().count == 4, "preview must mutate ZERO active rows")
        #expect(store.archivedItems().count == 2, "preview must mutate ZERO archive rows")

        // 2. Real run archives both losers into dupSurvivor and purges the >30d old archive!
        let report = await MemorySleepService.run(store: store, config: config, now: now)
        #expect(report.isDryRun == false)
        #expect(report.exactDuplicatesArchived == 2)
        #expect(report.purgedArchivesCount == 1)

        #expect(store.item(id: dupSurvivor.id) != nil)
        #expect(store.item(id: differentNS.id) != nil)
        #expect(store.item(id: dupLoser1.id) == nil)
        #expect(store.item(id: dupLoser2.id) == nil)
        #expect(store.activeItems().count == 2)

        let archives = store.archivedItems()
        // 1 recent surviving archive + 2 newly archived exact_dup losers = 3 (old >30d purged!)
        #expect(archives.count == 3)
        let exactDupArchives = archives.filter { $0.archivedReason == "exact_dup" }
        #expect(exactDupArchives.count == 2)
        #expect(exactDupArchives.allSatisfy { $0.mergedIntoId == dupSurvivor.id })
    }

    // MARK: - Sleep Service Test 2: Layer 1B Expired Temporary Pruning & Recall/Pin Protection

    @Test("Sleep Layer 1B prunes expired & untouched >30d temporary memories while protecting recalled and pinned items")
    func testSleepLayer1BExpiredTemporaryPruningAndProtections() async throws {
        let tempDir = try makeTempDir("sleep_layer1b_expiry")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let now = t0.addingTimeInterval(45 * 86_400) // +45 days

        // 1. Explicitly expired temporary item (expiresAt < now) -> MUST archive.
        let explicitExpired = try #require(store.addManual(
            category: .project,
            content: "Book flights for Osaka conference",
            keywords: ["osaka", "conference"],
            durability: .temporary,
            expiresAt: now.addingTimeInterval(-2 * 86_400),
            now: now.addingTimeInterval(-10 * 86_400)
        ))

        // 2. Untouched temporary item >30d old with recallCount == 0 -> MUST archive.
        let untouchedOldTemp = try #require(store.addManual(
            category: .project,
            content: "Temporary staging cluster ip 10.0.4.22",
            keywords: ["staging", "cluster"],
            durability: .temporary,
            expiresAt: nil,
            now: t0
        ))

        // 3. Old temporary item (>30d) WITHOUT expiresAt, but RECALLED (recallCount > 0) -> MUST SURVIVE!
        let recalledOldTemp = try #require(store.addManual(
            category: .project,
            content: "Active benchmark harness for Metal shader latency",
            keywords: ["metal", "shader", "benchmark"],
            durability: .temporary,
            expiresAt: nil,
            now: t0
        ))
        _ = store.recallStructured(query: "Metal shader benchmark", markRecalled: true, now: t0.addingTimeInterval(10 * 86_400))
        #expect(store.item(id: recalledOldTemp.id)?.recallCount == 1)

        // 4. Pinned temporary item even with past expiresAt -> MUST SURVIVE!
        let pinnedTemp = try #require(store.addManual(
            category: .project,
            content: "Pinned temporary launch checklist",
            keywords: ["launch", "checklist"],
            isPinned: true,
            durability: .temporary,
            expiresAt: now.addingTimeInterval(-5 * 86_400),
            now: t0
        ))

        // 5. Permanent untouched old item -> MUST SURVIVE!
        let permanentOld = try #require(store.addManual(
            category: .decision,
            content: "Use Swift Testing framework for all new suites",
            durability: .permanent,
            now: t0
        ))

        let report = await MemorySleepService.run(
            store: store,
            config: MemorySleepConfig(temporaryTtlDays: 30, llmEnabled: false),
            now: now
        )

        #expect(report.expiredTemporaryArchived == 2)
        #expect(store.item(id: explicitExpired.id) == nil)
        #expect(store.item(id: untouchedOldTemp.id) == nil)

        #expect(store.item(id: recalledOldTemp.id) != nil, "recalled temporary item without explicit expiresAt must survive")
        #expect(store.item(id: pinnedTemp.id) != nil, "pinned temporary item must survive")
        #expect(store.item(id: permanentOld.id) != nil, "permanent item must survive")

        let expiredArchives = store.archivedItems().filter { $0.archivedReason == "expired" }
        #expect(expiredArchives.count == 2)
        #expect(Set(expiredArchives.map(\.originalId)) == Set([explicitExpired.id, untouchedOldTemp.id]))
    }

    // MARK: - Sleep Service Test 3: Layer 2 Similarity Merge & Temporal Mediation

    @Test("Sleep Layer 2 clusters near-duplicates via Union-Find, archives losers with mergedIntoId, and respects distinct dates")
    func testSleepLayer2SimilarityMergeAndTemporalMediation() async throws {
        let tempDir = try makeTempDir("sleep_layer2_similarity")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = PersonalMemoryStore(directoryURL: tempDir)
        let now = Date(timeIntervalSince1970: 1_768_000_000)

        // Near-duplicate pair (non-exact, minor wording difference, sim >= 0.94)
        let survivor = try #require(store.addManual(
            category: .decision,
            content: "Purah uses SQLite WAL mode with FTS5 unicode61 for personal memory storage",
            salience: 5,
            durability: .permanent,
            now: now
        ))
        let nearDup = try #require(store.addManual(
            category: .decision,
            content: "Purah uses SQLite WAL mode with FTS5 unicode61 for personal memory storage!",
            salience: 2,
            durability: .temporary,
            now: now.addingTimeInterval(-3600)
        ))
        // Make sure nearDup is genuinely non-exact (not caught by Layer 1A) by adding a minor word difference:
        let nearDupEdited = try #require(store.updateContent(
            id: nearDup.id,
            content: "Purah uses SQLite WAL mode with FTS5 unicode61 for personal memory storages",
            now: now.addingTimeInterval(-3500)
        ))

        // Distinct-date pair: almost identical wording except distinct dates -> MUST NOT auto-merge in Layer 2!
        let dateA = try #require(store.addManual(
            category: .project,
            content: "Release train freeze window scheduled for 2026-05-01 on main branch",
            salience: 3,
            now: now
        ))
        let dateB = try #require(store.addManual(
            category: .project,
            content: "Release train freeze window scheduled for 2026-05-15 on main branch",
            salience: 3,
            now: now
        ))

        let report = await MemorySleepService.run(
            store: store,
            config: MemorySleepConfig(similarityMergeThreshold: 0.94, llmMergeLowThreshold: 0.72, llmEnabled: false),
            now: now
        )

        #expect(report.exactDuplicatesArchived == 0)
        #expect(report.similarityMerged == 1)
        #expect(store.item(id: survivor.id) != nil)
        #expect(store.item(id: nearDupEdited.id) == nil)
        #expect(store.item(id: dateA.id) != nil, "distinct date A must not be auto-merged without LLM")
        #expect(store.item(id: dateB.id) != nil, "distinct date B must not be auto-merged without LLM")

        let mergedArchive = try #require(store.archivedItems().first(where: { $0.originalId == nearDupEdited.id }))
        #expect(mergedArchive.archivedReason == "similarity_merge")
        #expect(mergedArchive.mergedIntoId == survivor.id)
    }

    // MARK: - Sleep Service Test 4: Layer 3 LLM Lossless Chinese Synthesis & Empty-Synthesis Safety Guard

    @Test("Sleep Layer 3 synthesizes a 3-item Chinese cluster losslessly and refuses to wipe a cluster on empty synthesis")
    func testSleepLayer3ChineseSynthesisAndEmptySynthesisGuard() async throws {
        // Part A: Successful lossless Chinese synthesis.
        let dirSuccess = try makeTempDir("sleep_layer3_zh")
        defer { try? FileManager.default.removeItem(at: dirSuccess) }

        let store = PersonalMemoryStore(directoryURL: dirSuccess)
        let now = Date(timeIntervalSince1970: 1_768_000_000)

        let m1 = try #require(store.addManual(
            category: .decision,
            content: "Purah 长期记忆系统采用 SQLite WAL 模式进行本地持久化存储",
            salience: 3,
            durability: .permanent,
            now: now.addingTimeInterval(-3 * 86_400)
        ))
        let m2 = try #require(store.addManual(
            category: .decision,
            content: "Purah 长期记忆系统采用 SQLite FTS5 unicode61 进行全文检索存储",
            salience: 3,
            durability: .permanent,
            now: now.addingTimeInterval(-2 * 86_400)
        ))
        let m3 = try #require(store.addManual(
            category: .decision,
            content: "Purah 长期记忆系统采用 SQLite 30 天软归档保留策略进行持久化保护",
            salience: 3,
            durability: .permanent,
            now: now.addingTimeInterval(-1 * 86_400)
        ))

        let synthesizedText = "Purah 长期记忆系统采用 SQLite WAL 持久化、FTS5 unicode61 全文检索，并配备 30 天软归档保留策略防止误删。"
        let mockJSON = """
        <think>合并三条关于 Purah 长期记忆 SQLite 架构的中文记忆</think>
        ```json
        {
          "delete": ["\(m1.id)", "\(m2.id)", "\(m3.id)"],
          "synthesize": [
            {"content": "\(synthesizedText)", "durability": "permanent"}
          ]
        }
        ```
        """
        let assistant = await makeMockSSEService(responseContent: mockJSON)
        let settings = makeOpenAISettings()

        let config = MemorySleepConfig(
            similarityMergeThreshold: 0.94,
            llmMergeLowThreshold: 0.72,
            llmEnabled: true
        )

        // Verify preview first leaves store untouched.
        let preview = await MemorySleepService.preview(
            store: store,
            config: config,
            settings: settings,
            assistant: assistant,
            now: now
        )
        #expect(preview.llmSynthesizedCount == 1)
        #expect(preview.llmArchivedCount == 3)
        #expect(preview.synthesisProposals.first?.content == synthesizedText)
        #expect(store.activeItems().count == 3)

        // Execute real run!
        let report = await MemorySleepService.run(
            store: store,
            config: config,
            settings: settings,
            assistant: assistant,
            now: now
        )
        #expect(report.llmSynthesizedCount == 1)
        #expect(report.llmArchivedCount == 3)

        let active = store.activeItems()
        #expect(active.count == 1)
        let synthesizedItem = try #require(active.first)
        #expect(synthesizedItem.content == synthesizedText)
        #expect(synthesizedItem.durability == .permanent)
        #expect(synthesizedItem.category == .decision)

        let llmArchives = store.archivedItems().filter { $0.archivedReason == "llm_merge" }
        #expect(llmArchives.count == 3)
        #expect(Set(llmArchives.map(\.originalId)) == Set([m1.id, m2.id, m3.id]))
        #expect(llmArchives.allSatisfy { $0.mergedIntoId == synthesizedItem.id })

        // Part B: Guard against destructive LLM returning delete without synthesis!
        let dirGuard = try makeTempDir("sleep_layer3_guard")
        defer { try? FileManager.default.removeItem(at: dirGuard) }

        let guardStore = PersonalMemoryStore(directoryURL: dirGuard)
        let g1 = try #require(guardStore.addManual(
            category: .project,
            content: "Purah 长期记忆系统采用 SQLite WAL 模式持久化",
            now: now
        ))
        let g2 = try #require(guardStore.addManual(
            category: .project,
            content: "Purah 长期记忆系统采用 SQLite FTS5 全文检索",
            now: now
        ))

        let destructiveAssistant = await makeMockSSEService(
            responseContent: #"{"delete":["\#(g1.id)","\#(g2.id)"],"synthesize":[]}"#
        )

        let guardReport = await MemorySleepService.run(
            store: guardStore,
            config: config,
            settings: settings,
            assistant: destructiveAssistant,
            now: now
        )
        #expect(guardReport.llmSynthesizedCount == 0)
        #expect(guardReport.llmArchivedCount == 0)
        #expect(guardStore.activeItems().count == 2, "must refuse to wipe cluster when synthesis is empty")
        #expect(guardStore.archivedItems().isEmpty)
    }

    // MARK: - Crystal Service Test 1: Normalization, Prose Stripping & Appellation Extraction

    @Test("Crystal normalizeTerm rejects generic stop-terms and numbers while normalizing brackets & ASCII casing")
    func testCrystalNormalizationProseStrippingAndExtraction() {
        // Rejected generic & invalid terms
        #expect(MemoryCrystalService.normalizeTerm("问题") == nil)
        #expect(MemoryCrystalService.normalizeTerm("功能") == nil)
        #expect(MemoryCrystalService.normalizeTerm("方案") == nil)
        #expect(MemoryCrystalService.normalizeTerm("project") == nil)
        #expect(MemoryCrystalService.normalizeTerm("Project") == nil)
        #expect(MemoryCrystalService.normalizeTerm("code") == nil)
        #expect(MemoryCrystalService.normalizeTerm("1234") == nil)
        #expect(MemoryCrystalService.normalizeTerm("2026-03-15") == nil)
        #expect(MemoryCrystalService.normalizeTerm("a") == nil)
        #expect(MemoryCrystalService.normalizeTerm(String(repeating: "x", count: 25)) == nil)

        // Valid normalized terms
        #expect(MemoryCrystalService.normalizeTerm("《PurahCore》") == "purahcore")
        #expect(MemoryCrystalService.normalizeTerm("【SwiftTerm】") == "swiftterm")
        #expect(MemoryCrystalService.normalizeTerm("\"MemoryBook\"") == "memorybook")
        #expect(MemoryCrystalService.normalizeTerm("《深海引擎》") == "深海引擎")
        #expect(MemoryCrystalService.normalizeTerm("  edge-rail  ") == "edge-rail")

        // Prose stripping drops fenced code, XML tags, and >240 char pasted log lines
        let longLogLine = String(repeating: "INFO 2026-03-15T12:00:00Z trace=abcdef ", count: 10)
        let rawInput = """
        <personal_memory>Injected memory block should be stripped</personal_memory>
        Working on 《深海引擎》 and PurahCore edge-rail architecture.
        ```swift
        struct IgnoredCodeBlock { let x = 1 }
        ```
        \(longLogLine)
        Also check `SwiftTerm` integration.
        """
        let prose = MemoryCrystalService.stripToUserProse(rawInput)
        #expect(!prose.contains("Injected memory block"))
        #expect(!prose.contains("IgnoredCodeBlock"))
        #expect(!prose.contains("trace=abcdef"))
        #expect(prose.contains("深海引擎"))
        #expect(prose.contains("PurahCore"))

        let extracted = MemoryCrystalService.extractDeterministicAppellations(from: rawInput)
        let normalizedExtracted = Set(extracted.compactMap(MemoryCrystalService.normalizeTerm))
        #expect(normalizedExtracted.contains("深海引擎"))
        #expect(normalizedExtracted.contains("purahcore"))
        #expect(normalizedExtracted.contains("edge-rail"))
        #expect(normalizedExtracted.contains("swiftterm"))
    }

    // MARK: - Crystal Service Test 2: Dispersion Gate & Retroactive Backfill

    @Test("Crystal dispersion gate counts same-turn repeats once and advances latent -> contour -> nucleus with retroactive backfill")
    func testCrystalDispersionGateAndRetroactiveBackfill() throws {
        let tempDir = try makeTempDir("crystal_dispersion")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = MemoryCrystalService(directoryURL: tempDir)
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        // 1. Repeat a term 10x in a single turn (same array + repeated calls with same turnId) -> counts ONCE!
        let repeated = Array(repeating: "PurahCore", count: 10)
        let r1 = service.recordTurnTerms(
            repeated,
            occurrence: CrystalOccurrence(sessionId: "sess-1", turnId: "turn-1", day: "2026-03-01"),
            now: t0
        )
        #expect(r1.recordedTerms == ["purahcore"])
        #expect(r1.newlyContouredTerms.isEmpty)
        #expect(r1.newlyNucleated.isEmpty)

        // Re-submitting same turnId in a second call must also be ignored!
        let r1Dup = service.recordTurnTerms(
            ["PurahCore"],
            occurrence: CrystalOccurrence(sessionId: "sess-1", turnId: "turn-1", day: "2026-03-01"),
            now: t0.addingTimeInterval(5)
        )
        #expect(r1Dup.recordedTerms.isEmpty)
        #expect(service.termStatus(for: "PurahCore") == .latent)
        #expect(service.contourCount() == 0)

        // 2. Mention across 8 distinct turns in a SINGLE session on a SINGLE day (spread == 1 < 2) -> NEVER nucleates!
        for i in 1...8 {
            let singleDayRes = service.recordTurnTerms(
                ["SingleDayOnly"],
                occurrence: CrystalOccurrence(sessionId: "sess-mono", turnId: "mono-\(i)", day: "2026-03-01"),
                now: t0.addingTimeInterval(Double(i) * 60)
            )
            #expect(singleDayRes.newlyNucleated.isEmpty)
        }
        #expect(service.termStatus(for: "SingleDayOnly") == .latent)

        // 3. Spread "PurahCore" across turns & >=2 days/sessions:
        // Turns 2..4 (crossing into day 2 / sess-2) -> reaches contour at turn 4!
        let schedule: [(sess: String, turn: String, day: String)] = [
            ("sess-1", "turn-2", "2026-03-01"),
            ("sess-1", "turn-3", "2026-03-01"),
            ("sess-2", "turn-4", "2026-03-02"), // count=4, turns=4, spread=2 -> CONTOUR!
            ("sess-2", "turn-5", "2026-03-02"),
            ("sess-2", "turn-6", "2026-03-03"),
            ("sess-3", "turn-7", "2026-03-03"),
            ("sess-3", "turn-8", "2026-03-04")  // count=8, turns=8, spread=4 -> NUCLEUS!
        ]

        var contouredAtTurn: String? = nil
        var nucleatedCrystal: MemoryCrystal? = nil

        for (offset, step) in schedule.enumerated() {
            let res = service.recordTurnTerms(
                ["PurahCore"],
                occurrence: CrystalOccurrence(sessionId: step.sess, turnId: step.turn, day: step.day),
                now: t0.addingTimeInterval(Double(offset + 2) * 3600)
            )
            if !res.newlyContouredTerms.isEmpty {
                contouredAtTurn = step.turn
                #expect(service.contourCount() == 1)
                #expect(service.termStatus(for: "PurahCore") == .contour)
            }
            if let created = res.newlyNucleated.first {
                nucleatedCrystal = created
            }
        }

        #expect(contouredAtTurn == "turn-4")
        let crystal = try #require(nucleatedCrystal)
        #expect(crystal.origin == .nucleus)
        #expect(crystal.stage == .candidate)
        #expect(crystal.dormant == false)
        #expect(crystal.mentionCount == 8)
        // Full retroactive occurrence backfill across all 8 historical turns!
        #expect(crystal.turnIds.count == 8)
        #expect(crystal.turnIds.contains("turn-1"))
        #expect(crystal.turnIds.contains("turn-8"))
        #expect(Set(crystal.sessionIds) == Set(["sess-1", "sess-2", "sess-3"]))
        #expect(Set(crystal.days) == Set(["2026-03-01", "2026-03-02", "2026-03-03", "2026-03-04"]))
        #expect(service.contourCount() == 0, "contour count decrements once promoted to nucleus")
        #expect(service.termStatus(for: "PurahCore") == .nucleus)

        // Verify disk persistence across fresh reopen.
        let reopened = MemoryCrystalService(directoryURL: tempDir)
        let persisted = try #require(reopened.crystal(id: crystal.id))
        #expect(persisted.turnIds.count == 8)
        #expect(persisted.mentionCount == 8)
    }

    // MARK: - Crystal Service Test 3: Idle Auto-Sleep (14 Days) & Auto-Wake on Re-Mention

    @Test("Idle candidate nucleus auto-sleeps after 14 days and wakes automatically when mentioned again")
    func testCrystalIdleAutoSleepAndWake() throws {
        let tempDir = try makeTempDir("crystal_idle_wake")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let thresholds = CrystalThresholds(
            contourCount: 2,
            contourTurns: 2,
            contourSpread: 2,
            nucleusCount: 5,
            nucleusTurns: 5,
            nucleusSpread: 2,
            dormantAfterDays: 14
        )
        let service = MemoryCrystalService(directoryURL: tempDir, thresholds: thresholds)
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)

        var created: MemoryCrystal?
        for i in 1...5 {
            let day = i <= 2 ? "2026-03-01" : "2026-03-02"
            let res = service.recordTurnTerms(
                ["深海引擎"],
                occurrence: CrystalOccurrence(sessionId: "s-\(i % 2)", turnId: "t-\(i)", day: day),
                now: t0
            )
            if let c = res.newlyNucleated.first {
                created = c
            }
        }
        let nucleus = try #require(created)
        #expect(nucleus.dormant == false)

        // Day 10: still within 14-day window -> must NOT sleep.
        #expect(service.sweepIdleNuclei(now: t0.addingTimeInterval(10 * 86_400)) == 0)
        #expect(service.crystal(id: nucleus.id)?.dormant == false)

        // Day 15: > 14 days idle -> auto-sleeps!
        #expect(service.sweepIdleNuclei(now: t0.addingTimeInterval(15 * 86_400)) == 1)
        #expect(service.crystal(id: nucleus.id)?.dormant == true)
        #expect(service.candidateCrystals(includeDormant: false).isEmpty)
        #expect(service.dormantBackpack().contains(where: { $0.id == nucleus.id }))

        // Day 20: user mentions "深海引擎" again -> auto-wakes!
        let wakeResult = service.recordTurnTerms(
            ["深海引擎"],
            occurrence: CrystalOccurrence(sessionId: "s-wake", turnId: "t-wake", day: "2026-03-21"),
            now: t0.addingTimeInterval(20 * 86_400)
        )
        #expect(wakeResult.wokenCrystals.count == 1)
        #expect(wakeResult.wokenCrystals.first?.id == nucleus.id)
        #expect(service.crystal(id: nucleus.id)?.dormant == false)
        #expect(service.crystal(id: nucleus.id)?.mentionCount == 6)
    }

    // MARK: - Crystal Service Test 4: Hard 3-Slot Focus Seeds, Backpack & Active-Only Scanning

    @Test("Focus Seeds enforce hard 3-slot cap, backpack frees a slot, and scanActiveSeeds skips dormant backpack seeds")
    func testCrystalFocusSeedThreeSlotCapAndActiveOnlyScan() throws {
        let tempDir = try makeTempDir("crystal_seeds")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let service = MemoryCrystalService(directoryURL: tempDir)
        let now = Date(timeIntervalSince1970: 1_766_000_000)

        let seed1 = try service.plantSeed(name: "AlmaMemory", summary: "Long-term memory architecture", now: now)
        let seed2 = try service.plantSeed(name: "SwiftTerm", summary: "Embedded terminal PTY", now: now)
        let seed3 = try service.plantSeed(name: "EdgeRail", summary: "Co-planar 8pt bezel rail", now: now)

        #expect(seed1.slot == 1)
        #expect(seed2.slot == 2)
        #expect(seed3.slot == 3)
        #expect(service.activeSeeds().map(\.slot) == [1, 2, 3])

        // 4th active seed MUST throw .slotsFull!
        #expect(throws: MemoryCrystalError.slotsFull) {
            try service.plantSeed(name: "FourthFocus", now: now)
        }

        // Move seed2 to backpack (slot: nil) -> frees slot 2!
        let packedSeed2 = try service.setSeedSlot(id: seed2.id, slot: nil, now: now.addingTimeInterval(10))
        #expect(packedSeed2.slot == nil)
        #expect(packedSeed2.dormant == true)
        #expect(service.activeSeeds().map(\.id) == [seed1.id, seed3.id])

        // Planting a new seed now succeeds and takes the freed slot 2!
        let seed4 = try service.plantSeed(name: "GlassTheme", summary: "Liquid glass surface tokens", now: now.addingTimeInterval(20))
        #expect(seed4.slot == 2)
        #expect(service.activeSeeds().map(\.slot) == [1, 2, 3])

        // scanActiveSeeds matches active slotted seed1 ("AlmaMemory") and SKIPS dormant backpack seed2 ("SwiftTerm")!
        let matched = service.scanActiveSeeds(
            userText: "Today we are tuning AlmaMemory and fixing SwiftTerm scrollback.",
            occurrence: CrystalOccurrence(sessionId: "sess-scan", turnId: "turn-scan-1", day: "2026-03-10"),
            now: now.addingTimeInterval(30)
        )
        #expect(matched.map(\.id) == [seed1.id])
        #expect(service.crystal(id: seed1.id)?.mentionCount == 1)
        #expect(service.crystal(id: seed2.id)?.mentionCount == 0, "dormant backpack seed must NOT be scanned or mutated")
    }

    // MARK: - Crystal Service Test 5: User-Only Promotion Gate & Mechanical Co-Occurrence Relations

    @Test("promoteToFormal writes pinned permanent memory, releases seed slot, and relatedCrystals computes shared turns mechanically")
    func testCrystalPromotionToFormalAndMechanicalRelations() throws {
        let tempDir = try makeTempDir("crystal_promote_relations")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let memoryStore = PersonalMemoryStore(directoryURL: tempDir)
        let crystalService = MemoryCrystalService(memoryStore: memoryStore, thresholds: CrystalThresholds(
            contourCount: 2,
            contourTurns: 2,
            contourSpread: 2,
            nucleusCount: 3,
            nucleusTurns: 3,
            nucleusSpread: 2
        ))
        let now = Date(timeIntervalSince1970: 1_767_000_000)

        // Plant a Focus Seed in slot 1.
        let seed = try crystalService.plantSeed(name: "AlmaMemory", summary: "Initial seed note", now: now)
        #expect(seed.slot == 1)

        // Co-occur "AlmaMemory" (seed) and "PurahCore" (passive nucleus) on 2 shared turns,
        // plus 1 more turn for PurahCore alone so PurahCore nucleates.
        let sharedTurn1 = CrystalOccurrence(sessionId: "s-1", turnId: "shared-turn-1", day: "2026-03-01")
        let sharedTurn2 = CrystalOccurrence(sessionId: "s-2", turnId: "shared-turn-2", day: "2026-03-02")
        let soloTurn3 = CrystalOccurrence(sessionId: "s-2", turnId: "solo-turn-3", day: "2026-03-02")

        _ = crystalService.scanActiveSeeds(userText: "Designing AlmaMemory inside PurahCore", occurrence: sharedTurn1, now: now)
        _ = crystalService.scanActiveSeeds(userText: "Testing AlmaMemory sleep pipeline in PurahCore", occurrence: sharedTurn2, now: now)

        _ = crystalService.recordTurnTerms(["PurahCore"], occurrence: sharedTurn1, now: now)
        _ = crystalService.recordTurnTerms(["PurahCore"], occurrence: sharedTurn2, now: now)
        let nucleateRes = crystalService.recordTurnTerms(["PurahCore"], occurrence: soloTurn3, now: now)
        let purahNucleus = try #require(nucleateRes.newlyNucleated.first)

        // Promote seed to formal crystal -> writes pinned permanent .project memory and releases slot 1!
        let (formalCrystal, memory) = try crystalService.promoteToFormal(
            id: seed.id,
            editedSummary: "AlmaMemory is Purah's three-layer sleep consolidation and crystallization engine",
            into: memoryStore,
            now: now.addingTimeInterval(100)
        )

        #expect(formalCrystal.stage == .formal)
        #expect(formalCrystal.slot == nil, "promoting a seed must release its Focus Seed slot")
        #expect(formalCrystal.dormant == false)
        #expect(formalCrystal.formalAt != nil)
        #expect(formalCrystal.promotedMemoryId == memory.id)
        #expect(crystalService.activeSeeds().isEmpty)

        #expect(memory.isPinned == true)
        #expect(memory.durability == .permanent)
        #expect(memory.category == .project)
        #expect(memory.content.contains("AlmaMemory"))
        #expect(memoryStore.item(id: memory.id)?.isPinned == true)

        // Mechanically derived relations: formalCrystal & purahNucleus share exactly 2 turns!
        let relations = crystalService.relatedCrystals(for: formalCrystal.id)
        #expect(relations.count == 1)
        let firstRel = try #require(relations.first)
        #expect(firstRel.id == purahNucleus.id)
        #expect(firstRel.name == "PurahCore")
        #expect(firstRel.stage == .candidate)
        #expect(firstRel.sharedTurns == 2)

        // Symmetric check from purahNucleus side sees formalCrystal with stage == .formal!
        let reverseRelations = crystalService.relatedCrystals(for: purahNucleus.id)
        #expect(reverseRelations.count == 1)
        let firstReverse = try #require(reverseRelations.first)
        #expect(firstReverse.id == formalCrystal.id)
        #expect(firstReverse.stage == .formal)
        #expect(firstReverse.sharedTurns == 2)

        // Verify dismissCandidate & deleteCrystal cleanly update state.
        crystalService.dismissCandidate(id: purahNucleus.id, now: now.addingTimeInterval(200))
        #expect(crystalService.crystal(id: purahNucleus.id)?.dormant == true)
        crystalService.deleteCrystal(id: purahNucleus.id)
        #expect(crystalService.crystal(id: purahNucleus.id) == nil)
        #expect(crystalService.relatedCrystals(for: formalCrystal.id).isEmpty)
    }
}
