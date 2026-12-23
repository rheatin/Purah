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

    public static func findMatches(
        query: String,
        candidates: [PersonalResonanceCandidate],
        limit: Int = 3,
        minimumScore: Double = 0.34,
        now: Date = Date()
    ) -> [PersonalResonanceMatch] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let normalizedQuery = normalizeText(query)
        guard normalizedQuery.count >= 2 else { return [] }

        let queryTokens = tokenize(normalizedQuery)
        guard !queryTokens.anchorTokens.isEmpty || !queryTokens.cjkUnigrams.isEmpty else {
            return []
        }

        let sentenceEmbedding = resolveSentenceEmbedding(for: query)

        var matches: [PersonalResonanceMatch] = []
        matches.reserveCapacity(min(limit, candidates.count))

        for candidate in candidates {
            let normalizedSnippet = normalizeText(candidate.snippet)
            let normalizedTitle = normalizeText(candidate.title)

            // Exact-duplicate suppression so pasting clipboard text does not echo itself.
            if !normalizedSnippet.isEmpty && normalizedSnippet == normalizedQuery {
                continue
            }
            if normalizedSnippet.isEmpty && !normalizedTitle.isEmpty && normalizedTitle == normalizedQuery {
                continue
            }

            let combinedRaw = [candidate.title, candidate.snippet, candidate.subtitle ?? ""]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: " ")
            let normalizedCandidate = normalizeText(combinedRaw)
            guard !normalizedCandidate.isEmpty else { continue }

            let candidateTokens = tokenize(normalizedCandidate)
            let (lexicalScore, matchedTerms) = scoreLexical(
                query: normalizedQuery,
                queryTokens: queryTokens,
                candidateNormalized: normalizedCandidate,
                candidateTitleNormalized: normalizedTitle,
                candidateTokens: candidateTokens
            )

            let embeddingSim: Double
            if let sentenceEmbedding {
                let candidateDoc = String(combinedRaw.prefix(320))
                let distance = sentenceEmbedding.distance(
                    between: String(query.prefix(240)),
                    and: candidateDoc,
                    distanceType: .cosine
                )
                if distance.isFinite && distance >= 0.0 && distance <= 2.0 {
                    embeddingSim = max(0.0, min(1.0, 1.0 - distance))
                } else {
                    embeddingSim = 0.0
                }
            } else {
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

            let daysOld = max(0.0, now.timeIntervalSince(candidate.timestamp) / 86_400.0)
            let recencyBonus = 0.08 * exp(-daysOld / 30.0)
            let pinnedBonus = candidate.isPinned ? 0.06 : 0.0
            let totalScore = min(1.0, contentScore + recencyBonus + pinnedBonus)

            guard totalScore >= minimumScore else { continue }

            matches.append(
                PersonalResonanceMatch(
                    candidate: candidate,
                    score: totalScore,
                    matchedTerms: matchedTerms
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

    // MARK: - Tokenization & Scoring Helpers

    private static func normalizeText(_ raw: String) -> String {
        raw.lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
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

    private static func resolveSentenceEmbedding(for text: String) -> NLEmbedding? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let lang = recognizer.dominantLanguage else { return nil }
        return NLEmbedding.sentenceEmbedding(for: lang)
    }
}
