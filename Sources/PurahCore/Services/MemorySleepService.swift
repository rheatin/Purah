// Sources/PurahCore/Services/MemorySleepService.swift
import Foundation

public struct MemorySleepConfig: Sendable, Equatable {
    public var temporaryTtlDays: Int
    public var archiveRetentionDays: Int
    public var similarityMergeThreshold: Double
    public var llmMergeLowThreshold: Double
    public var llmEnabled: Bool
    public var maxClusterSize: Int

    public init(
        temporaryTtlDays: Int = 30,
        archiveRetentionDays: Int = 30,
        similarityMergeThreshold: Double = 0.94,
        llmMergeLowThreshold: Double = 0.72,
        llmEnabled: Bool = true,
        maxClusterSize: Int = 20
    ) {
        self.temporaryTtlDays = max(1, temporaryTtlDays)
        self.archiveRetentionDays = max(0, archiveRetentionDays)
        self.similarityMergeThreshold = min(1.0, max(0.0, similarityMergeThreshold))
        self.llmMergeLowThreshold = min(self.similarityMergeThreshold, max(0.0, llmMergeLowThreshold))
        self.llmEnabled = llmEnabled
        self.maxClusterSize = max(2, maxClusterSize)
    }
}

public struct MemorySleepArchiveProposal: Identifiable, Sendable, Equatable {
    public var id: String
    public var content: String
    public var reason: String
    public var mergedIntoId: String?

    public init(
        id: String,
        content: String,
        reason: String,
        mergedIntoId: String? = nil
    ) {
        self.id = id
        self.content = content
        self.reason = reason
        self.mergedIntoId = mergedIntoId
    }
}

public struct MemorySleepSynthesisProposal: Identifiable, Sendable, Equatable {
    public var id: String
    public var content: String
    public var durability: PersonalMemoryDurability
    public var category: PersonalMemoryCategory
    public var sourceIds: [String]

    public init(
        id: String = UUID().uuidString,
        content: String,
        durability: PersonalMemoryDurability,
        category: PersonalMemoryCategory,
        sourceIds: [String]
    ) {
        self.id = id
        self.content = content
        self.durability = durability
        self.category = category
        self.sourceIds = sourceIds
    }
}

public struct MemorySleepReport: Sendable, Equatable {
    public var examinedCount: Int
    public var exactDuplicatesArchived: Int
    public var expiredTemporaryArchived: Int
    public var similarityMerged: Int
    public var llmSynthesizedCount: Int
    public var llmArchivedCount: Int
    public var purgedArchivesCount: Int
    public var archiveProposals: [MemorySleepArchiveProposal]
    public var synthesisProposals: [MemorySleepSynthesisProposal]
    public var isDryRun: Bool
    public var runAt: Date

    public var totalActionsProposed: Int {
        archiveProposals.count + synthesisProposals.count
    }

    public init(
        examinedCount: Int = 0,
        exactDuplicatesArchived: Int = 0,
        expiredTemporaryArchived: Int = 0,
        similarityMerged: Int = 0,
        llmSynthesizedCount: Int = 0,
        llmArchivedCount: Int = 0,
        purgedArchivesCount: Int = 0,
        archiveProposals: [MemorySleepArchiveProposal] = [],
        synthesisProposals: [MemorySleepSynthesisProposal] = [],
        isDryRun: Bool = true,
        runAt: Date = Date()
    ) {
        self.examinedCount = examinedCount
        self.exactDuplicatesArchived = exactDuplicatesArchived
        self.expiredTemporaryArchived = expiredTemporaryArchived
        self.similarityMerged = similarityMerged
        self.llmSynthesizedCount = llmSynthesizedCount
        self.llmArchivedCount = llmArchivedCount
        self.purgedArchivesCount = purgedArchivesCount
        self.archiveProposals = archiveProposals
        self.synthesisProposals = synthesisProposals
        self.isDryRun = isDryRun
        self.runAt = runAt
    }
}

public enum MemorySleepService {

    public static func preview(
        store: PersonalMemoryStore,
        config: MemorySleepConfig = MemorySleepConfig(),
        settings: AISettingsSnapshot? = nil,
        assistant: AIAssistantService? = nil,
        now: Date = Date()
    ) async -> MemorySleepReport {
        await execute(
            store: store,
            config: config,
            settings: settings,
            assistant: assistant,
            isDryRun: true,
            now: now
        )
    }

    @discardableResult
    public static func run(
        store: PersonalMemoryStore,
        config: MemorySleepConfig = MemorySleepConfig(),
        settings: AISettingsSnapshot? = nil,
        assistant: AIAssistantService? = nil,
        now: Date = Date()
    ) async -> MemorySleepReport {
        await execute(
            store: store,
            config: config,
            settings: settings,
            assistant: assistant,
            isDryRun: false,
            now: now
        )
    }

    // MARK: - Core 3-Layer Pipeline

    private static func execute(
        store: PersonalMemoryStore,
        config: MemorySleepConfig,
        settings: AISettingsSnapshot?,
        assistant: AIAssistantService?,
        isDryRun: Bool,
        now: Date
    ) async -> MemorySleepReport {
        let allActive = store.activeItems()
        var archivedIds = Set<String>()
        var archiveProposals: [MemorySleepArchiveProposal] = []
        var synthesisProposals: [MemorySleepSynthesisProposal] = []

        var exactDuplicatesArchived = 0
        var expiredTemporaryArchived = 0
        var similarityMerged = 0
        var llmSynthesizedCount = 0
        var llmArchivedCount = 0

        // MARK: Layer 1A — Normalized Exact Duplicates (Zero LLM)
        struct ExactGroupKey: Hashable {
            let namespace: String
            let memoryType: PersonalMemoryType
            let normalized: String
        }

        var exactGroups: [ExactGroupKey: [PersonalMemoryItem]] = [:]
        var exactGroupOrder: [ExactGroupKey] = []
        for item in allActive {
            let normalized = normalizeForExactDedup(item.content)
            guard !normalized.isEmpty else { continue }
            let key = ExactGroupKey(
                namespace: item.namespace,
                memoryType: item.memoryType,
                normalized: normalized
            )
            if exactGroups[key] == nil {
                exactGroupOrder.append(key)
            }
            exactGroups[key, default: []].append(item)
        }

        for key in exactGroupOrder {
            guard let group = exactGroups[key], group.count > 1 else { continue }
            let ranked = group.sorted(by: ranksAheadForSurvival)
            let survivor = ranked[0]
            for loser in ranked.dropFirst() {
                guard archivedIds.insert(loser.id).inserted else { continue }
                let proposal = MemorySleepArchiveProposal(
                    id: loser.id,
                    content: loser.content,
                    reason: "exact_dup",
                    mergedIntoId: survivor.id
                )
                archiveProposals.append(proposal)
                exactDuplicatesArchived += 1
                if !isDryRun {
                    store.archiveMemory(
                        id: loser.id,
                        reason: "exact_dup",
                        mergedIntoId: survivor.id,
                        now: now
                    )
                }
            }
        }

        // MARK: Layer 1B — Expired Temporary Pruning (Zero LLM)
        for item in allActive where !archivedIds.contains(item.id) {
            guard item.durability == .temporary, !item.isPinned else { continue }
            let isExpired: Bool
            if let expiresAt = item.expiresAt {
                isExpired = expiresAt < now
            } else {
                let referenceDate = max(item.createdAt, item.updatedAt)
                let ageDays = now.timeIntervalSince(referenceDate) / 86_400.0
                isExpired = ageDays > Double(config.temporaryTtlDays) && item.recallCount == 0
            }
            guard isExpired else { continue }

            archivedIds.insert(item.id)
            let proposal = MemorySleepArchiveProposal(
                id: item.id,
                content: item.content,
                reason: "expired",
                mergedIntoId: nil
            )
            archiveProposals.append(proposal)
            expiredTemporaryArchived += 1
            if !isDryRun {
                store.archiveMemory(
                    id: item.id,
                    reason: "expired",
                    mergedIntoId: nil,
                    now: now
                )
            }
        }

        // MARK: Layer 2 — Similarity Clustering (Union-Find, Off-MainActor)
        let clusterCandidates = allActive.filter { !archivedIds.contains($0.id) && !$0.isPinned }
        let layer2Result: Layer2ClusteringResult
        if clusterCandidates.count >= 2 && !Task.isCancelled {
            layer2Result = await Task.detached(priority: .utility) {
                computeSimilarityClusters(
                    candidates: clusterCandidates,
                    similarityMergeThreshold: config.similarityMergeThreshold,
                    llmMergeLowThreshold: config.llmMergeLowThreshold
                )
            }.value
        } else {
            layer2Result = Layer2ClusteringResult(similarityMerges: [], llmClusters: [])
        }

        for merge in layer2Result.similarityMerges {
            guard !archivedIds.contains(merge.id) else { continue }
            archivedIds.insert(merge.id)
            archiveProposals.append(merge)
            similarityMerged += 1
            if !isDryRun {
                store.archiveMemory(
                    id: merge.id,
                    reason: merge.reason,
                    mergedIntoId: merge.mergedIntoId,
                    now: now
                )
            }
        }

        // MARK: Layer 3 — LLM Lossless Cluster Synthesis (0.72 <= sim < 0.94)
        if config.llmEnabled,
           let settings,
           let assistant,
           settings.provider != .localCLI,
           !layer2Result.llmClusters.isEmpty {
            for rawCluster in layer2Result.llmClusters {
                if Task.isCancelled { break }
                let activeCluster = rawCluster
                    .filter { !archivedIds.contains($0.id) }
                    .sorted(by: ranksAheadForSurvival)
                guard activeCluster.count >= 2 else { continue }

                let boundedCluster = Array(activeCluster.prefix(config.maxClusterSize))
                guard let outcome = await synthesizeClusterWithLLM(
                    cluster: boundedCluster,
                    settings: settings,
                    assistant: assistant
                ) else {
                    continue
                }

                let validClusterMap = Dictionary(uniqueKeysWithValues: boundedCluster.map { ($0.id, $0) })
                let validDeleteIds = outcome.deleteIds.filter {
                    validClusterMap[$0] != nil && !archivedIds.contains($0)
                }
                let validSyntheses = outcome.syntheses.filter {
                    !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }

                // Safety invariant: NEVER delete/wipe a cluster if LLM returns empty synthesis,
                // and avoid inserting duplicates when LLM chose not to delete any source memories.
                guard !validSyntheses.isEmpty, !validDeleteIds.isEmpty else {
                    continue
                }

                let sourceItems = validDeleteIds.compactMap { validClusterMap[$0] }
                let dominantCategory = resolvedClusterCategory(for: sourceItems)
                let clusterNamespace = boundedCluster[0].namespace
                let clusterMemoryType = boundedCluster[0].memoryType
                let maxSalience = max(2, sourceItems.map(\.salience).max() ?? 2)
                let defaultDurability: PersonalMemoryDurability = sourceItems.contains(where: { $0.durability == .permanent })
                    ? .permanent
                    : .temporary

                var insertedSynthesisIds: [String] = []
                for entry in validSyntheses {
                    let cleanContent = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanContent.isEmpty else { continue }
                    let resolvedDurability = entry.durability ?? defaultDurability

                    let synthesisId: String
                    if !isDryRun {
                        guard let created = store.addManual(
                            category: dominantCategory,
                            content: cleanContent,
                            keywords: PersonalMemoryStore.extractKeywords(from: cleanContent),
                            namespace: clusterNamespace,
                            memoryType: clusterMemoryType,
                            relatedAppBundleId: sourceItems.compactMap(\.relatedAppBundleId).first,
                            isPinned: false,
                            salience: maxSalience,
                            durability: resolvedDurability,
                            expiresAt: nil,
                            now: now
                        ) else {
                            continue
                        }
                        synthesisId = created.id
                    } else {
                        synthesisId = UUID().uuidString
                    }

                    insertedSynthesisIds.append(synthesisId)
                    synthesisProposals.append(
                        MemorySleepSynthesisProposal(
                            id: synthesisId,
                            content: cleanContent,
                            durability: resolvedDurability,
                            category: dominantCategory,
                            sourceIds: validDeleteIds
                        )
                    )
                    llmSynthesizedCount += 1
                }

                guard let primarySynthesisId = insertedSynthesisIds.first else {
                    continue
                }

                for delId in validDeleteIds {
                    guard let sourceItem = validClusterMap[delId],
                          archivedIds.insert(delId).inserted else { continue }
                    archiveProposals.append(
                        MemorySleepArchiveProposal(
                            id: delId,
                            content: sourceItem.content,
                            reason: "llm_merge",
                            mergedIntoId: primarySynthesisId
                        )
                    )
                    llmArchivedCount += 1
                    if !isDryRun {
                        store.archiveMemory(
                            id: delId,
                            reason: "llm_merge",
                            mergedIntoId: primarySynthesisId,
                            now: now
                        )
                    }
                }
            }
        }

        // MARK: Archive Retention Purge (run mode only)
        let purgedArchivesCount: Int
        if !isDryRun {
            purgedArchivesCount = store.purgeExpiredArchives(
                retentionDays: config.archiveRetentionDays,
                now: now
            )
        } else {
            purgedArchivesCount = 0
        }

        return MemorySleepReport(
            examinedCount: allActive.count,
            exactDuplicatesArchived: exactDuplicatesArchived,
            expiredTemporaryArchived: expiredTemporaryArchived,
            similarityMerged: similarityMerged,
            llmSynthesizedCount: llmSynthesizedCount,
            llmArchivedCount: llmArchivedCount,
            purgedArchivesCount: purgedArchivesCount,
            archiveProposals: archiveProposals,
            synthesisProposals: synthesisProposals,
            isDryRun: isDryRun,
            runAt: now
        )
    }

    // MARK: - Layer 1A Helpers

    public static func normalizeForExactDedup(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var collapsed = ""
        collapsed.reserveCapacity(trimmed.utf8.count)
        var inSpace = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !inSpace {
                    collapsed.append(" ")
                    inSpace = true
                }
            } else if scalar.isASCII && scalar.value >= 65 && scalar.value <= 90 {
                if let lowered = Unicode.Scalar(scalar.value + 32) {
                    collapsed.unicodeScalars.append(lowered)
                }
                inSpace = false
            } else {
                collapsed.unicodeScalars.append(scalar)
                inSpace = false
            }
        }

        let trailingPunct = CharacterSet(charactersIn: ".!?,;:。！？，；：…、")
        var result = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = result.unicodeScalars.last, trailingPunct.contains(last) {
            result.unicodeScalars.removeLast()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return result
    }

    internal static func ranksAheadForSurvival(_ lhs: PersonalMemoryItem, _ rhs: PersonalMemoryItem) -> Bool {
        if lhs.isPinned != rhs.isPinned {
            return lhs.isPinned && !rhs.isPinned
        }
        let lhsPerm = lhs.durability == .permanent
        let rhsPerm = rhs.durability == .permanent
        if lhsPerm != rhsPerm {
            return lhsPerm && !rhsPerm
        }
        if lhs.salience != rhs.salience {
            return lhs.salience > rhs.salience
        }
        if lhs.recallCount != rhs.recallCount {
            return lhs.recallCount > rhs.recallCount
        }
        if lhs.updatedAt != rhs.updatedAt {
            return lhs.updatedAt > rhs.updatedAt
        }
        return lhs.id < rhs.id
    }

    // MARK: - Layer 2 Helpers (Union-Find + Temporal Mediation)

    private struct Layer2ClusteringResult: Sendable {
        let similarityMerges: [MemorySleepArchiveProposal]
        let llmClusters: [[PersonalMemoryItem]]
    }

    private struct DisjointSet {
        private var parent: [Int]

        init(count: Int) {
            self.parent = Array(0..<count)
        }

        mutating func find(_ x: Int) -> Int {
            var root = x
            while parent[root] != root {
                root = parent[root]
            }
            var curr = x
            while parent[curr] != root {
                let next = parent[curr]
                parent[curr] = root
                curr = next
            }
            return root
        }

        mutating func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb {
                if ra < rb {
                    parent[rb] = ra
                } else {
                    parent[ra] = rb
                }
            }
        }
    }

    private struct PairKey: Hashable {
        let a: Int
        let b: Int
        init(_ i: Int, _ j: Int) {
            self.a = min(i, j)
            self.b = max(i, j)
        }
    }

    private static func computeSimilarityClusters(
        candidates: [PersonalMemoryItem],
        similarityMergeThreshold: Double,
        llmMergeLowThreshold: Double
    ) -> Layer2ClusteringResult {
        struct BucketKey: Hashable {
            let namespace: String
            let memoryType: PersonalMemoryType
        }

        var buckets: [BucketKey: [PersonalMemoryItem]] = [:]
        var bucketOrder: [BucketKey] = []
        for item in candidates {
            let key = BucketKey(namespace: item.namespace, memoryType: item.memoryType)
            if buckets[key] == nil {
                bucketOrder.append(key)
            }
            buckets[key, default: []].append(item)
        }

        var similarityMerges: [MemorySleepArchiveProposal] = []
        var llmClusters: [[PersonalMemoryItem]] = []

        for key in bucketOrder {
            guard let items = buckets[key], items.count >= 2 else { continue }
            let profiles = items.map { PersonalResonanceEngine.makeSimilarityProfile(for: $0.content, includeEmbedding: true) }
            let temporalSets = items.map { extractTemporalTokens(from: $0.content) }

            var dsu = DisjointSet(count: items.count)
            var pairSims: [PairKey: Double] = [:]

            for i in 0..<(items.count - 1) {
                for j in (i + 1)..<items.count {
                    let sim = PersonalResonanceEngine.pairwiseSimilarity(profiles[i], profiles[j])
                    if sim >= llmMergeLowThreshold {
                        dsu.union(i, j)
                        pairSims[PairKey(i, j)] = sim
                    }
                }
            }

            var components: [Int: [Int]] = [:]
            var componentOrder: [Int] = []
            for idx in 0..<items.count {
                let root = dsu.find(idx)
                if components[root] == nil {
                    componentOrder.append(root)
                }
                components[root, default: []].append(idx)
            }

            for root in componentOrder {
                guard let indices = components[root], indices.count >= 2 else { continue }
                let sortedIndices = indices.sorted { ranksAheadForSurvival(items[$0], items[$1]) }
                var mergedOut = Set<Int>()
                var survivingIndices: [Int] = []

                for idx in sortedIndices {
                    var mergedIntoSurvivor: Int? = nil
                    for survivorIdx in survivingIndices {
                        let sim = pairSims[PairKey(survivorIdx, idx)]
                            ?? PersonalResonanceEngine.pairwiseSimilarity(profiles[survivorIdx], profiles[idx])
                        if sim >= similarityMergeThreshold &&
                            !requiresTemporalMediation(temporalSets[survivorIdx], temporalSets[idx]) {
                            mergedIntoSurvivor = survivorIdx
                            break
                        }
                    }

                    if let survivorIdx = mergedIntoSurvivor {
                        mergedOut.insert(idx)
                        similarityMerges.append(
                            MemorySleepArchiveProposal(
                                id: items[idx].id,
                                content: items[idx].content,
                                reason: "similarity_merge",
                                mergedIntoId: items[survivorIdx].id
                            )
                        )
                    } else {
                        survivingIndices.append(idx)
                    }
                }

                if survivingIndices.count >= 2 {
                    llmClusters.append(survivingIndices.map { items[$0] })
                }
            }
        }

        return Layer2ClusteringResult(
            similarityMerges: similarityMerges,
            llmClusters: llmClusters
        )
    }

    public static func requiresTemporalMediation(_ textA: String, _ textB: String) -> Bool {
        requiresTemporalMediation(
            extractTemporalTokens(from: textA),
            extractTemporalTokens(from: textB)
        )
    }

    private static func requiresTemporalMediation(_ setA: Set<String>, _ setB: Set<String>) -> Bool {
        guard !setA.isEmpty || !setB.isEmpty else { return false }
        return setA != setB
    }

    private static let temporalRegexes: [NSRegularExpression] = {
        let patterns = [
            #"\b20\d{2}[-/.]\d{1,2}[-/.]\d{1,2}\b"#,
            #"\b\d{1,2}/\d{1,2}\b"#,
            #"\b20\d{2}\b"#,
            #"\bQ[1-4]\b"#,
            #"\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\s+\d{1,2}\b"#,
            #"\d{1,2}月\d{1,2}[日号號]?"#,
            #"\b(?:deadline|due|until|before|by\s+(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday))\b"#,
            #"(?:截止|到期|明天|后天|下周|下週|本月|月底|年底)"#
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    }()

    private static func extractTemporalTokens(from text: String) -> Set<String> {
        guard !text.isEmpty else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var tokens = Set<String>()
        for regex in temporalRegexes {
            for match in regex.matches(in: text, options: [], range: fullRange) {
                let raw = nsText.substring(with: match.range)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if !raw.isEmpty {
                    tokens.insert(raw)
                }
            }
        }
        return tokens
    }

    // MARK: - Layer 3 Helpers (LLM Lossless Cluster Synthesis)

    public static let llmSynthesisSystemPrompt = """
    You are Purah's sleep-time lossless memory consolidation engine.
    Given a cluster of related active personal memories, decide whether redundant or fragmented items should be consolidated into fewer, richer lossless memories.

    Output ONLY valid raw JSON with no prose or markdown fences:
    {"delete": ["id1", "id2"], "synthesize": [{"content": "consolidated lossless memory", "durability": "permanent"}]}

    Hard constraints:
    1. ZERO information loss: every specific fact, preference, number, date, file path, symbol, and architectural decision from deleted memories MUST be preserved in the synthesized memory.
    2. NEVER delete the entire cluster without producing at least one non-empty item in "synthesize".
    3. STRICT LANGUAGE PRESERVATION: Write every synthesized memory in the EXACT original language of the source memories (e.g., Chinese memories -> Chinese synthesis, NEVER translate into English). Keep code symbols and product names verbatim.
    4. NEVER invent facts, assumptions, or details not present in the source memories.
    5. Preserve durability accurately ("permanent" for lasting identity/preferences/architecture; "temporary" only if all merged facts are short-lived).
    6. If the memories represent distinct non-redundant facts that should stay separate, return {"delete": [], "synthesize": []}.
    """

    private struct LLMSynthesisOutcome: Sendable {
        struct Entry: Sendable {
            let content: String
            let durability: PersonalMemoryDurability?
        }
        let deleteIds: [String]
        let syntheses: [Entry]
    }

    private static func synthesizeClusterWithLLM(
        cluster: [PersonalMemoryItem],
        settings: AISettingsSnapshot,
        assistant: AIAssistantService
    ) async -> LLMSynthesisOutcome? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"

        let lines = cluster.map { item -> String in
            let dateStamp = formatter.string(from: item.updatedAt)
            return "[\(item.id)] (\(item.category.rawValue), \(item.durability.rawValue), \(dateStamp)) \(item.content)"
        }.joined(separator: "\n")

        let userPrompt = """
        Related memory cluster (\(cluster.count) items):
        \(lines)

        Consolidate overlapping memories losslessly, or return empty arrays if they should remain separate.
        """

        let request = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: userPrompt)],
            settings: settings,
            systemPromptOverride: llmSynthesisSystemPrompt
        )

        do {
            let rawOutput = try await assistant.streamChat(request)
            let strippedThink = AIThinkAndChoicesParser.parse(raw: rawOutput).cleanText
            return parseLLMSynthesisOutcome(from: strippedThink)
        } catch {
            DiagnosticLogger.shared.warn("Memory", "Sleep-time LLM cluster synthesis skipped: \(error.localizedDescription)")
            return nil
        }
    }

    private static func parseLLMSynthesisOutcome(from raw: String) -> LLMSynthesisOutcome? {
        let jsonString = extractJSONObjectString(from: raw)
        guard let data = jsonString.data(using: .utf8) else { return nil }

        struct RawSynthesisItem: Decodable {
            let content: String?
            let durability: String?
        }

        struct RawPayload: Decodable {
            let delete: [String]?
            let synthesize: [RawSynthesisItem]?
        }

        guard let payload = try? JSONDecoder().decode(RawPayload.self, from: data) else {
            return nil
        }

        var seenDeletes = Set<String>()
        var deleteIds: [String] = []
        for id in payload.delete ?? [] {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seenDeletes.insert(trimmed).inserted {
                deleteIds.append(trimmed)
            }
        }

        var syntheses: [LLMSynthesisOutcome.Entry] = []
        for item in payload.synthesize ?? [] {
            let content = (item.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            let rawDur = item.durability?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let durability = rawDur.flatMap(PersonalMemoryDurability.init(rawValue:))
            syntheses.append(.init(content: content, durability: durability))
        }

        return LLMSynthesisOutcome(deleteIds: deleteIds, syntheses: syntheses)
    }

    private static func extractJSONObjectString(from raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") {
            if let firstNewline = trimmed.firstIndex(of: "\n") {
                trimmed = String(trimmed[trimmed.index(after: firstNewline)...])
            }
            if let closingFence = trimmed.range(of: "```", options: .backwards) {
                trimmed = String(trimmed[..<closingFence.lowerBound])
            }
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let openBrace = trimmed.firstIndex(of: "{"),
           let closeBrace = trimmed.lastIndex(of: "}"),
           openBrace <= closeBrace {
            return String(trimmed[openBrace...closeBrace])
        }
        return trimmed
    }

    private static func resolvedClusterCategory(for items: [PersonalMemoryItem]) -> PersonalMemoryCategory {
        guard let first = items.first else { return .project }
        var counts: [PersonalMemoryCategory: Int] = [:]
        for item in items {
            counts[item.category, default: 0] += 1
        }
        let sorted = items.sorted(by: ranksAheadForSurvival)
        var bestCategory = first.category
        var bestCount = -1
        for item in sorted {
            let c = counts[item.category, default: 0]
            if c > bestCount {
                bestCount = c
                bestCategory = item.category
            }
        }
        return bestCategory
    }
}
