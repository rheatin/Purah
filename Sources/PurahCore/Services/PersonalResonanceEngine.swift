import Foundation
import NaturalLanguage

public enum PersonalResonanceSourceKind: String, Sendable, Codable, CaseIterable {
    case memory
    case episodicDigest
    case note
    case clipboard
    case shelf

    public var systemIcon: String {
        switch self {
        case .memory: return "brain.head.profile"
        case .episodicDigest: return "clock.arrow.circlepath"
        case .note: return "note.text"
        case .clipboard: return "doc.on.clipboard"
        case .shelf: return "tray.and.arrow.down"
        }
    }

    public var localizationKey: String {
        switch self {
        case .memory: return "ai.resonance.source.memory"
        case .episodicDigest: return "ai.resonance.source.episodicDigest"
        case .note: return "ai.resonance.source.note"
        case .clipboard: return "ai.resonance.source.clipboard"
        case .shelf: return "ai.resonance.source.shelf"
        }
    }
}

public struct PersonalResonanceCandidate: Identifiable, Sendable, Equatable {
    public let id: String
    public let source: PersonalResonanceSourceKind
    public let title: String
    public let snippet: String
    public let timestamp: Date
    public let isPinned: Bool
    public let subtitle: String?

    public init(
        id: String,
        source: PersonalResonanceSourceKind,
        title: String,
        snippet: String,
        timestamp: Date = Date(),
        isPinned: Bool = false,
        subtitle: String? = nil
    ) {
        self.id = id
        self.source = source
        self.title = title
        self.snippet = snippet
        self.timestamp = timestamp
        self.isPinned = isPinned
        self.subtitle = subtitle
    }
}

public struct PersonalResonanceMatch: Identifiable, Sendable, Equatable {
    public let id: String
    public let candidate: PersonalResonanceCandidate
    public let score: Double
    public let matchedTerms: [String]

    public init(
        id: String? = nil,
        candidate: PersonalResonanceCandidate,
        score: Double,
        matchedTerms: [String]
    ) {
        self.id = id ?? candidate.id
        self.candidate = candidate
        self.score = score
        self.matchedTerms = matchedTerms
    }
}

public enum PersonalResonanceEngine {
    private static let latinStopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "into", "your", "you",
        "are", "was", "were", "have", "has", "had", "not", "but", "can", "will",
        "would", "could", "should", "what", "when", "where", "which", "who", "why",
        "how", "about", "all", "any", "each", "more", "most", "some", "such", "than",
        "then", "them", "they", "their", "there", "these", "those", "very", "just",
        "also", "only", "our", "out", "use", "using", "used", "make", "need", "help",
        "please", "want", "like", "know", "look", "did", "does", "doing", "been"
    ]

    private static let cjkStopwords: Set<Unicode.Scalar> = [
        "的", "了", "在", "是", "我", "有", "和", "就", "不", "人", "都", "一", "这",
        "中", "上", "来", "个", "到", "说", "们", "为", "子", "也", "与", "把", "被",
        "让", "给", "对", "很", "吗", "呢", "吧", "啊", "嘛", "请", "帮", "想", "要",
        "會", "会", "這", "說", "們", "為", "與", "請", "幫"
    ]

    private struct TokenProfile {
        let latinTerms: [String]
        let cjkBigrams: [String]
        let cjkUnigrams: [String]
        let anchorTokens: [String]
        let tokenSet: Set<String>
    }

    private struct LexicalPreScored {
        let candidate: PersonalResonanceCandidate
        let combinedRaw: String
        let lexicalScore: Double
        let matchedTerms: [String]
    }

    private final class SentenceEmbeddingCache: @unchecked Sendable {
        private final class VectorBox: @unchecked Sendable {
            let unitVector: [Float]
            init(unitVector: [Float]) {
                self.unitVector = unitVector
            }
        }

        private let cacheLock = NSLock()
        private let inferenceLock = NSLock()
        private var embeddings: [NLLanguage: NLEmbedding?] = [:]
        private let vectorCache: NSCache<NSString, VectorBox> = {
            let c = NSCache<NSString, VectorBox>()
            c.countLimit = 256
            return c
        }()

        func embedding(for language: NLLanguage) -> NLEmbedding? {
            cacheLock.lock()
            if let cached = embeddings[language] {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()

            let loaded = NLEmbedding.sentenceEmbedding(for: language)

            cacheLock.lock()
            embeddings[language] = loaded
            cacheLock.unlock()
            return loaded
        }

        func unitVector(
            for text: String,
            language: NLLanguage,
            using embedding: NLEmbedding,
            cacheResult: Bool
        ) -> [Float]? {
            let cacheKey: NSString? = cacheResult ? ("\(language.rawValue):\(text)" as NSString) : nil
            if let cacheKey, let cached = vectorCache.object(forKey: cacheKey) {
                return cached.unitVector
            }

            inferenceLock.lock()
            let raw = embedding.vector(for: text)
            inferenceLock.unlock()

            guard let raw, !raw.isEmpty else { return nil }
            var normSq: Double = 0.0
            for v in raw {
                normSq += v * v
            }
            guard normSq > 0.0, normSq.isFinite else { return nil }
            let invNorm = Float(1.0 / sqrt(normSq))
            let unit = raw.map { Float($0) * invNorm }

            if let cacheKey {
                vectorCache.setObject(VectorBox(unitVector: unit), forKey: cacheKey)
            }
            return unit
        }

        static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 0.0 }
            var dot: Float = 0.0
            for i in 0..<a.count {
                dot += a[i] * b[i]
            }
            guard dot.isFinite else { return 0.0 }
            return max(0.0, min(1.0, Double(dot)))
        }
    }

    private static let embeddingCache = SentenceEmbeddingCache()
    private static let neuralRerankLimit = 16

    public static func findMatches(
        query: String,
        candidates: [PersonalResonanceCandidate],
        limit: Int = 3,
        minimumScore: Double = 0.34,
        now: Date = Date()
    ) -> [PersonalResonanceMatch] {
        guard limit > 0, !candidates.isEmpty, !Task.isCancelled else { return [] }

        let normalizedQuery = normalizeText(query)
        guard normalizedQuery.count >= 2 else { return [] }

        let queryTokens = tokenize(normalizedQuery)
        guard !queryTokens.anchorTokens.isEmpty || !queryTokens.cjkUnigrams.isEmpty else {
            return []
        }

        // Stage 1: Fast pure-Swift lexical pre-scoring across all candidates.
        var preScored: [LexicalPreScored] = []
        preScored.reserveCapacity(candidates.count)

        for candidate in candidates {
            if Task.isCancelled { return [] }

            let normalizedSnippet = normalizeText(candidate.snippet)
            let normalizedTitle = normalizeText(candidate.title)

            // Exact-duplicate suppression so pasting clipboard text does not echo itself.
            if !normalizedSnippet.isEmpty && normalizedSnippet == normalizedQuery {
                continue
            }
            if normalizedSnippet.isEmpty && !normalizedTitle.isEmpty && normalizedTitle == normalizedQuery {
                continue
            }

            let normalizedSubtitle = candidate.subtitle.map(normalizeText) ?? ""
            var normalizedParts: [String] = []
            normalizedParts.reserveCapacity(3)
            if !normalizedTitle.isEmpty { normalizedParts.append(normalizedTitle) }
            if !normalizedSnippet.isEmpty { normalizedParts.append(normalizedSnippet) }
            if !normalizedSubtitle.isEmpty { normalizedParts.append(normalizedSubtitle) }
            let normalizedCandidate = normalizedParts.joined(separator: " ")
            guard !normalizedCandidate.isEmpty else { continue }

            let combinedRaw: String
            if let subtitle = candidate.subtitle, !subtitle.isEmpty {
                combinedRaw = "\(candidate.title) \(candidate.snippet) \(subtitle)"
            } else if candidate.snippet.isEmpty {
                combinedRaw = candidate.title
            } else if candidate.title.isEmpty {
                combinedRaw = candidate.snippet
            } else {
                combinedRaw = "\(candidate.title) \(candidate.snippet)"
            }

            let candidateTokens = tokenize(normalizedCandidate)
            let (lexicalScore, matchedTerms) = scoreLexical(
                query: normalizedQuery,
                queryTokens: queryTokens,
                candidateNormalized: normalizedCandidate,
                candidateTitleNormalized: normalizedTitle,
                candidateTokens: candidateTokens
            )

            preScored.append(
                LexicalPreScored(
                    candidate: candidate,
                    combinedRaw: combinedRaw,
                    lexicalScore: lexicalScore,
                    matchedTerms: matchedTerms
                )
            )
        }

        guard !preScored.isEmpty, !Task.isCancelled else { return [] }

        // Rank by lexical score first, breaking ties by pinned + recency so neural reranking
        // focuses only on the top shortlist without starving pinned/recent semantic matches.
        preScored.sort { lhs, rhs in
            if abs(lhs.lexicalScore - rhs.lexicalScore) > 0.001 {
                return lhs.lexicalScore > rhs.lexicalScore
            }
            if lhs.candidate.isPinned != rhs.candidate.isPinned {
                return lhs.candidate.isPinned && !rhs.candidate.isPinned
            }
            return lhs.candidate.timestamp > rhs.candidate.timestamp
        }

        // Stage 2: Resolve language, cached NLEmbedding, and query vector ONCE, and only run
        // neural similarity on the top shortlist (with cached candidate vectors).
        let shortlistCount = min(neuralRerankLimit, preScored.count)
        let resolvedEmbedding = resolveSentenceEmbedding(for: query)
        let queryVector: [Float]?
        if let resolved = resolvedEmbedding, !Task.isCancelled {
            queryVector = embeddingCache.unitVector(
                for: String(query.prefix(240)),
                language: resolved.language,
                using: resolved.embedding,
                cacheResult: false
            )
        } else {
            queryVector = nil
        }

        var matches: [PersonalResonanceMatch] = []
        matches.reserveCapacity(min(limit, preScored.count))

        for (index, entry) in preScored.enumerated() {
            if Task.isCancelled { return [] }

            let lexicalScore = entry.lexicalScore
            let embeddingSim: Double
            if index < shortlistCount, let resolved = resolvedEmbedding, let queryVector {
                let candidateDoc = String(entry.combinedRaw.prefix(320))
                if let candidateVec = embeddingCache.unitVector(
                    for: candidateDoc,
                    language: resolved.language,
                    using: resolved.embedding,
                    cacheResult: true
                ) {
                    embeddingSim = SentenceEmbeddingCache.cosineSimilarity(queryVector, candidateVec)
                } else {
                    embeddingSim = 0.0
                }
            } else {
                if lexicalScore <= 0.0 {
                    break
                }
                embeddingSim = 0.0
            }

            let contentScore: Double
            if lexicalScore > 0.0 {
                let blended = 0.72 * lexicalScore + 0.28 * embeddingSim
                contentScore = min(1.0, max(lexicalScore, blended))
            } else if embeddingSim >= 0.65 {
                contentScore = embeddingSim * 0.75
            } else {
                contentScore = 0.0
            }

            guard contentScore > 0.15 else { continue }

            let daysOld = max(0.0, now.timeIntervalSince(entry.candidate.timestamp) / 86_400.0)
            let recencyBonus = 0.08 * exp(-daysOld / 30.0)
            let pinnedBonus = entry.candidate.isPinned ? 0.06 : 0.0
            let totalScore = min(1.0, contentScore + recencyBonus + pinnedBonus)

            guard totalScore >= minimumScore else { continue }

            matches.append(
                PersonalResonanceMatch(
                    candidate: entry.candidate,
                    score: totalScore,
                    matchedTerms: entry.matchedTerms
                )
            )
        }

        matches.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 0.001 {
                return lhs.score > rhs.score
            }
            if lhs.candidate.isPinned != rhs.candidate.isPinned {
                return lhs.candidate.isPinned && !rhs.candidate.isPinned
            }
            return lhs.candidate.timestamp > rhs.candidate.timestamp
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    public static func promptBlock(
        for matches: [PersonalResonanceMatch],
        maxChars: Int = 1_400
    ) -> String {
        guard !matches.isEmpty, maxChars > 0 else { return "" }
        let header = "<resonant_personal_context>\n"
        let footer = "\n</resonant_personal_context>"
        let budget = max(80, maxChars - header.count - footer.count)

        var lines: [String] = []
        var used = 0

        for match in matches {
            let c = match.candidate
            let cleanTitle = singleLine(c.title, maxChars: 64)
            let cleanSnippet = singleLine(c.snippet, maxChars: 240)
            let sub = c.subtitle.map { singleLine($0, maxChars: 48) }
            let prefix = sub.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            let line: String
            if cleanSnippet.isEmpty {
                line = "- [\(c.source.rawValue)] \(cleanTitle)\(prefix)"
            } else if cleanTitle.isEmpty || cleanSnippet.lowercased().hasPrefix(cleanTitle.lowercased()) {
                line = "- [\(c.source.rawValue)] \(cleanSnippet)\(prefix)"
            } else {
                line = "- [\(c.source.rawValue)] \(cleanTitle)\(prefix): \(cleanSnippet)"
            }
            let cost = line.count + (lines.isEmpty ? 0 : 1)
            if used + cost > budget {
                break
            }
            lines.append(line)
            used += cost
        }

        guard !lines.isEmpty else { return "" }
        return header + lines.joined(separator: "\n") + footer
    }

    // MARK: - Shared Similarity & Embedding Helpers (Sleep / Crystal Reuse)

    internal struct TextSimilarityProfile: Sendable {
        let rawText: String
        let normalized: String
        let anchorSet: Set<String>
        let charBigrams: Set<String>
        let language: NLLanguage?
        let unitVector: [Float]?
    }

    internal static func makeSimilarityProfile(
        for text: String,
        includeEmbedding: Bool = true
    ) -> TextSimilarityProfile {
        let normalized = normalizeText(text)
        let tokens = tokenize(normalized)
        let anchorSet = tokens.anchorTokens.isEmpty ? tokens.tokenSet : Set(tokens.anchorTokens)
        let charBigrams = makeCharacterBigrams(normalized)

        var resolvedLang: NLLanguage? = nil
        var unitVec: [Float]? = nil
        if includeEmbedding, normalized.count >= 2, let resolved = resolveSentenceEmbedding(for: text) {
            resolvedLang = resolved.language
            unitVec = embeddingCache.unitVector(
                for: String(text.prefix(320)),
                language: resolved.language,
                using: resolved.embedding,
                cacheResult: true
            )
        }

        return TextSimilarityProfile(
            rawText: String(text.prefix(320)),
            normalized: normalized,
            anchorSet: anchorSet,
            charBigrams: charBigrams,
            language: resolvedLang,
            unitVector: unitVec
        )
    }

    internal static func pairwiseSimilarity(
        _ lhs: TextSimilarityProfile,
        _ rhs: TextSimilarityProfile
    ) -> Double {
        if lhs.normalized.isEmpty || rhs.normalized.isEmpty {
            return 0.0
        }
        if lhs.normalized == rhs.normalized {
            return 1.0
        }

        let tokenJaccard = jaccardSimilarity(lhs.anchorSet, rhs.anchorSet)
        let bigramDice = diceSimilarity(lhs.charBigrams, rhs.charBigrams)
        let lexicalSim = max(tokenJaccard, 0.45 * tokenJaccard + 0.55 * bigramDice)

        let embeddingSim: Double?
        if let langA = lhs.language, let langB = rhs.language, langA == langB,
           let vecA = lhs.unitVector, let vecB = rhs.unitVector {
            embeddingSim = SentenceEmbeddingCache.cosineSimilarity(vecA, vecB)
        } else if let langA = lhs.language,
                  let vecA = lhs.unitVector,
                  let embA = embeddingCache.embedding(for: langA),
                  let vecBInA = embeddingCache.unitVector(
                    for: rhs.rawText,
                    language: langA,
                    using: embA,
                    cacheResult: true
                  ) {
            embeddingSim = SentenceEmbeddingCache.cosineSimilarity(vecA, vecBInA)
        } else {
            embeddingSim = nil
        }

        guard let embeddingSim else {
            return min(1.0, max(0.0, lexicalSim))
        }

        let blended = 0.45 * lexicalSim + 0.55 * embeddingSim
        if lexicalSim >= 0.90 {
            return min(1.0, max(lexicalSim, blended))
        }
        if embeddingSim >= 0.72 && lexicalSim >= 0.20 {
            // Allow semantic cluster formation in [0.72, 0.92] for LLM synthesis,
            // while requiring high lexical similarity to cross the 0.94 auto-merge bar.
            return min(0.92, max(blended, embeddingSim))
        }
        return min(1.0, max(0.0, blended))
    }

    internal static func cachedSentenceCosineSimilarity(_ textA: String, _ textB: String) -> Double? {
        guard !textA.isEmpty, !textB.isEmpty else { return nil }
        guard let resolved = resolveSentenceEmbedding(for: textA) else { return nil }
        guard let vecA = embeddingCache.unitVector(
            for: String(textA.prefix(320)),
            language: resolved.language,
            using: resolved.embedding,
            cacheResult: true
        ),
        let vecB = embeddingCache.unitVector(
            for: String(textB.prefix(320)),
            language: resolved.language,
            using: resolved.embedding,
            cacheResult: true
        ) else {
            return nil
        }
        return SentenceEmbeddingCache.cosineSimilarity(vecA, vecB)
    }

    private static func makeCharacterBigrams(_ normalized: String) -> Set<String> {
        let scalars: [Unicode.Scalar] = normalized.unicodeScalars.filter {
            isCJKScalar($0) || CharacterSet.alphanumerics.contains($0)
        }
        guard scalars.count >= 2 else {
            return scalars.isEmpty ? [] : [String(scalars[0])]
        }
        var set = Set<String>()
        set.reserveCapacity(scalars.count)
        for i in 0..<(scalars.count - 1) {
            var bigram = ""
            bigram.unicodeScalars.append(scalars[i])
            bigram.unicodeScalars.append(scalars[i + 1])
            set.insert(bigram)
        }
        return set
    }

    private static func jaccardSimilarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0.0 }
        let intersectionCount = a.intersection(b).count
        let unionCount = a.count + b.count - intersectionCount
        guard unionCount > 0 else { return 0.0 }
        return Double(intersectionCount) / Double(unionCount)
    }

    private static func diceSimilarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        let total = a.count + b.count
        guard total > 0 else { return 0.0 }
        let intersectionCount = a.intersection(b).count
        return Double(2 * intersectionCount) / Double(total)
    }

    // MARK: - Tokenization & Scoring Helpers

    private static func normalizeText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(raw.utf8.count)
        var inWhitespace = true
        for scalar in raw.lowercased().unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !inWhitespace {
                    result.append(" ")
                    inWhitespace = true
                }
            } else {
                result.unicodeScalars.append(scalar)
                inWhitespace = false
            }
        }
        if result.last == " " {
            result.removeLast()
        }
        return result
    }

    private static func singleLine(_ raw: String, maxChars: Int) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= maxChars {
            return collapsed
        }
        return String(collapsed.prefix(max(0, maxChars - 1))) + "…"
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value)
    }

    private static func tokenize(_ normalized: String) -> TokenProfile {
        var latinTerms: [String] = []
        var seenLatin = Set<String>()
        var currentWord = ""

        var cjkUnigrams: [String] = []
        var seenCJKUni = Set<String>()
        var cjkBigrams: [String] = []
        var seenCJKBi = Set<String>()
        var currentCJKRun: [Unicode.Scalar] = []

        func flushLatin() {
            if currentWord.count >= 2 && !latinStopwords.contains(currentWord) {
                if seenLatin.insert(currentWord).inserted {
                    latinTerms.append(currentWord)
                }
            }
            currentWord.removeAll(keepingCapacity: true)
        }

        func flushCJK() {
            guard !currentCJKRun.isEmpty else { return }
            if currentCJKRun.count >= 2 {
                for i in 0..<(currentCJKRun.count - 1) {
                    let s1 = currentCJKRun[i]
                    let s2 = currentCJKRun[i + 1]
                    if cjkStopwords.contains(s1) && cjkStopwords.contains(s2) {
                        continue
                    }
                    let bi = String(s1) + String(s2)
                    if seenCJKBi.insert(bi).inserted {
                        cjkBigrams.append(bi)
                    }
                }
            }
            for scalar in currentCJKRun where !cjkStopwords.contains(scalar) {
                let uni = String(scalar)
                if seenCJKUni.insert(uni).inserted {
                    cjkUnigrams.append(uni)
                }
            }
            currentCJKRun.removeAll(keepingCapacity: true)
        }

        for scalar in normalized.unicodeScalars {
            if isCJKScalar(scalar) {
                flushLatin()
                currentCJKRun.append(scalar)
            } else if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" {
                flushCJK()
                currentWord.unicodeScalars.append(scalar)
            } else {
                flushLatin()
                flushCJK()
            }
        }
        flushLatin()
        flushCJK()

        var anchors: [String] = latinTerms
        if !cjkBigrams.isEmpty {
            anchors.append(contentsOf: cjkBigrams)
        } else if !cjkUnigrams.isEmpty {
            anchors.append(contentsOf: cjkUnigrams)
        }

        var tokenSet = Set<String>()
        tokenSet.formUnion(latinTerms)
        tokenSet.formUnion(cjkBigrams)
        tokenSet.formUnion(cjkUnigrams)

        return TokenProfile(
            latinTerms: latinTerms,
            cjkBigrams: cjkBigrams,
            cjkUnigrams: cjkUnigrams,
            anchorTokens: anchors,
            tokenSet: tokenSet
        )
    }

    private static func scoreLexical(
        query: String,
        queryTokens: TokenProfile,
        candidateNormalized: String,
        candidateTitleNormalized: String,
        candidateTokens: TokenProfile
    ) -> (score: Double, matchedTerms: [String]) {
        var matched: [String] = []
        var seenMatched = Set<String>()

        func recordMatch(_ term: String) {
            if seenMatched.insert(term).inserted && matched.count < 6 {
                matched.append(term)
            }
        }

        var latinHits = 0
        for term in queryTokens.latinTerms {
            if candidateTokens.tokenSet.contains(term) || candidateNormalized.contains(term) {
                latinHits += 1
                recordMatch(term)
            }
        }

        var bigramHits = 0
        for bi in queryTokens.cjkBigrams {
            if candidateTokens.tokenSet.contains(bi) || candidateNormalized.contains(bi) {
                bigramHits += 1
                recordMatch(bi)
            }
        }

        var unigramHits = 0
        for uni in queryTokens.cjkUnigrams {
            if candidateTokens.tokenSet.contains(uni) {
                unigramHits += 1
                if queryTokens.cjkBigrams.isEmpty {
                    recordMatch(uni)
                }
            }
        }

        let totalAnchors = queryTokens.latinTerms.count + (queryTokens.cjkBigrams.isEmpty ? queryTokens.cjkUnigrams.count : queryTokens.cjkBigrams.count)
        let anchorHits = latinHits + (queryTokens.cjkBigrams.isEmpty ? unigramHits : bigramHits)

        let anchorCoverage = totalAnchors > 0
            ? Double(anchorHits) / Double(totalAnchors)
            : 0.0

        let cjkUniCoverage = !queryTokens.cjkUnigrams.isEmpty
            ? Double(unigramHits) / Double(queryTokens.cjkUnigrams.count)
            : 0.0

        // Require at least one meaningful anchor hit, or strong CJK unigram overlap for short CJK phrases.
        guard anchorHits > 0 || cjkUniCoverage >= 0.65 else {
            return (0.0, [])
        }

        var titleBoost = 0.0
        if !candidateTitleNormalized.isEmpty {
            let titleHitCount = queryTokens.anchorTokens.filter { candidateTitleNormalized.contains($0) }.count
            if titleHitCount > 0 {
                titleBoost = min(0.18, Double(titleHitCount) / Double(max(1, totalAnchors)) * 0.18)
            }
        }

        let phraseBonus = (query.count >= 4 && query.count <= 48 && candidateNormalized.contains(query)) ? 0.15 : 0.0

        let rawScore: Double
        if !queryTokens.cjkUnigrams.isEmpty && queryTokens.latinTerms.isEmpty {
            rawScore = anchorCoverage * 0.72 + cjkUniCoverage * 0.28 + titleBoost + phraseBonus
        } else if !queryTokens.cjkUnigrams.isEmpty {
            rawScore = anchorCoverage * 0.78 + cjkUniCoverage * 0.14 + titleBoost + phraseBonus
        } else {
            rawScore = anchorCoverage * 0.88 + titleBoost + phraseBonus
        }

        return (min(1.0, rawScore), matched)
    }

    private static func resolveSentenceEmbedding(for text: String) -> (language: NLLanguage, embedding: NLEmbedding)? {
        let cjkCount = text.unicodeScalars.reduce(into: 0) { count, scalar in
            if isCJKScalar(scalar) { count += 1 }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let lang = recognizer.dominantLanguage {
            if lang == .english && cjkCount >= 4,
               let zhEmbedding = embeddingCache.embedding(for: .simplifiedChinese) {
                return (.simplifiedChinese, zhEmbedding)
            }
            if let embedding = embeddingCache.embedding(for: lang) {
                return (lang, embedding)
            }
        }
        if cjkCount >= 2, let zhEmbedding = embeddingCache.embedding(for: .simplifiedChinese) {
            return (.simplifiedChinese, zhEmbedding)
        }
        return nil
    }
}
