import Foundation

/// Keeps a chat request inside a rough token budget.
///
/// The HTTP providers accepted whatever history the session held, so a long
/// conversation eventually failed at the endpoint with an opaque 400. This
/// trims from the oldest end and leaves the system prompt and the newest turn
/// untouched. It is an estimate on purpose: a real tokenizer per provider
/// would be a dependency, and being wrong by 20% only costs margin.
public enum AIContextBudget {
    /// Rough characters per token. English runs near 4, CJK near 1.5; 3 is a
    /// deliberate underestimate that keeps CJK chats from overflowing.
    public static let charactersPerToken = 3

    public static let defaultTokenBudget = 24_000

    /// A conservative ceiling per transport. These are not the models' real
    /// windows: the point is to stay comfortably inside the smallest window a
    /// provider commonly runs with, so a long chat degrades by dropping old
    /// turns instead of failing at the endpoint.
    public static func tokenBudget(for provider: AIProviderKind) -> Int {
        switch provider {
        case .appleIntelligence:
            // The on-device model has a 4K window; leave room for the answer.
            return 3_000
        case .httpOllama:
            // Ollama's default num_ctx is often 2K-8K depending on the model.
            return 3_000
        case .httpOpenAI:
            // OpenAI-compatible endpoints may front a small local model.
            return 12_000
        case .httpAnthropic:
            return 48_000
        case .localCLI:
            // The CLI owns its own compaction; this only stops a runaway replay.
            return 24_000
        }
    }

    public static func estimatedTokens(_ text: String) -> Int {
        max(1, text.count / charactersPerToken)
    }

    /// Returns the messages that fit, newest kept first. The final user turn
    /// always survives: dropping the question is not a smaller request, it is
    /// a different one. The system prompt is sent separately and is charged
    /// against the budget rather than kept as a message.
    public static func fitting(
        _ messages: [AIChatMessage],
        systemPrompt: String?,
        provider: AIProviderKind = .httpOpenAI
    ) -> [AIChatMessage] {
        fitting(
            messages,
            systemPrompt: systemPrompt,
            tokenBudget: tokenBudget(for: provider)
        )
    }

    public static func fitting(
        _ messages: [AIChatMessage],
        systemPrompt: String?,
        tokenBudget: Int
    ) -> [AIChatMessage] {
        guard !messages.isEmpty else { return [] }

        var used = systemPrompt.map(estimatedTokens) ?? 0
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else {
            return Array(messages.suffix(1))
        }

        var keep = IndexSet()
        keep.insert(lastUserIndex)
        used += estimatedTokens(messageText(messages[lastUserIndex]))

        // Walk backwards from the newest turn. A message that would cross the
        // budget ends the walk, because keeping a gap in the middle of a
        // conversation reads worse than starting later.
        var index = messages.count - 1
        while index >= 0 {
            defer { index -= 1 }
            guard index != lastUserIndex else { continue }
            let message = messages[index]
            let cost = estimatedTokens(messageText(message))
            if used + cost > tokenBudget { break }
            used += cost
            keep.insert(index)
        }

        return messages.enumerated()
            .filter { keep.contains($0.offset) }
            .map(\.element)
    }

    public struct BudgetedConversation: Equatable, Sendable {
        public let keptMessages: [AIChatMessage]
        public let droppedMessages: [AIChatMessage]
        public let updatedRollingSummary: String?
        public let consolidatedMessageCount: Int
        public let effectiveSystemPrompt: String?

        public init(
            keptMessages: [AIChatMessage],
            droppedMessages: [AIChatMessage],
            updatedRollingSummary: String?,
            consolidatedMessageCount: Int,
            effectiveSystemPrompt: String?
        ) {
            self.keptMessages = keptMessages
            self.droppedMessages = droppedMessages
            self.updatedRollingSummary = updatedRollingSummary
            self.consolidatedMessageCount = consolidatedMessageCount
            self.effectiveSystemPrompt = effectiveSystemPrompt
        }
    }

    public static func fittingWithRollingSummary(
        _ messages: [AIChatMessage],
        existingSummary: String? = nil,
        previouslyConsolidatedCount: Int = 0,
        systemPrompt: String?,
        provider: AIProviderKind = .httpOpenAI,
        maxSummaryChars: Int = 1_600
    ) -> BudgetedConversation {
        fittingWithRollingSummary(
            messages,
            existingSummary: existingSummary,
            previouslyConsolidatedCount: previouslyConsolidatedCount,
            systemPrompt: systemPrompt,
            tokenBudget: tokenBudget(for: provider),
            maxSummaryChars: maxSummaryChars
        )
    }

    /// Compacts verbose tool previews and stale ephemeral context blocks (`> 600` chars)
    /// in turns older than the newest `preserveRecentAssistantTurns` assistant turns.
    /// Pure projection: never mutates stored `AIChatMessage` instances in session state.
    public static func clearingStaleToolOutputs(
        in messages: [AIChatMessage],
        preserveRecentAssistantTurns: Int = 2
    ) -> [AIChatMessage] {
        guard !messages.isEmpty else { return [] }
        let clampedPreserve = max(0, preserveRecentAssistantTurns)
        let assistantIndices = messages.indices.filter {
            messages[$0].role == .assistant && !messages[$0].isChapterBoundary
        }
        let olderAssistantCount = assistantIndices.count - clampedPreserve
        guard olderAssistantCount > 0 else { return messages }

        let cutoffIndex = assistantIndices[olderAssistantCount - 1]
        var projected = messages
        for idx in 0...cutoffIndex {
            var msg = projected[idx]
            guard !msg.isChapterBoundary else { continue }
            switch msg.role {
            case .assistant:
                if !msg.toolSteps.isEmpty {
                    for sIdx in msg.toolSteps.indices {
                        let step = msg.toolSteps[sIdx]
                        msg.toolSteps[sIdx].resultPreview = "[Cleared; \(step.qualifiedName) (\(step.durationMs)ms)]"
                    }
                    projected[idx] = msg
                }
            case .user:
                let compacted = compactStaleEphemeralBlocks(in: msg.content, minBlockChars: 600)
                if compacted != msg.content {
                    msg.content = compacted
                    projected[idx] = msg
                }
            case .system:
                break
            }
        }
        return projected
    }

    private static func compactStaleEphemeralBlocks(
        in content: String,
        minBlockChars: Int
    ) -> String {
        guard content.count > minBlockChars else { return content }
        let lines = content.components(separatedBy: "\n")
        var output: [String] = []
        var i = 0

        while i < lines.count {
            let trimmed = lines[i].trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()

            if let closingCandidates = ephemeralBlockClosingMarkers(forHeaderLowercased: lower) {
                let endIdx = findEphemeralBlockEnd(
                    lines: lines,
                    startIndex: i,
                    closingMarkersLowercased: closingCandidates
                )
                let slice = lines[i...endIdx]
                let blockText = slice.joined(separator: "\n")
                if blockText.count > minBlockChars {
                    output.append("[Earlier window/file context cleared]")
                } else {
                    output.append(contentsOf: slice)
                }
                i = endIdx + 1
            } else {
                output.append(lines[i])
                i += 1
            }
        }

        return output.joined(separator: "\n")
    }

    private static func ephemeralBlockClosingMarkers(forHeaderLowercased lower: String) -> [String]? {
        if lower.hasPrefix("[ambient screen context") {
            return ["[end of ambient screen context]", "[/ambient screen context]"]
        }
        if lower.hasPrefix("[active window context") {
            return ["[/active window context]", "[end of active window context]"]
        }
        if lower.hasPrefix("[workspace context") {
            return ["[end of workspace context]", "[/workspace context]"]
        }
        if lower.hasPrefix("[file:") || lower.hasPrefix("[attached local file:") {
            return ["[/file]", "[end of file]"]
        }
        if lower.hasPrefix("[directory:") || lower.hasPrefix("[built-in skill: directory listing") {
            return ["[/directory]", "[end of directory]"]
        }
        return nil
    }

    private static func findEphemeralBlockEnd(
        lines: [String],
        startIndex: Int,
        closingMarkersLowercased: [String]
    ) -> Int {
        if startIndex + 1 < lines.count {
            for j in (startIndex + 1)..<lines.count {
                let candidate = lines[j].trimmingCharacters(in: .whitespaces).lowercased()
                if closingMarkersLowercased.contains(candidate) {
                    return j
                }
            }
        }

        if startIndex + 1 < lines.count,
           lines[startIndex + 1].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            if startIndex + 2 < lines.count {
                for j in (startIndex + 2)..<lines.count {
                    if lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        return j
                    }
                }
            }
            return lines.count - 1
        }

        var j = startIndex + 1
        while j < lines.count {
            if lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                return j - 1
            }
            j += 1
        }
        return lines.count - 1
    }

    public static func fittingWithRollingSummary(
        _ messages: [AIChatMessage],
        existingSummary: String? = nil,
        previouslyConsolidatedCount: Int = 0,
        systemPrompt: String?,
        tokenBudget: Int,
        maxSummaryChars: Int = 1_600
    ) -> BudgetedConversation {
        guard !messages.isEmpty else {
            let effectivePrompt = injectRollingSummary(existingSummary, into: systemPrompt)
            return BudgetedConversation(
                keptMessages: [],
                droppedMessages: [],
                updatedRollingSummary: existingSummary,
                consolidatedMessageCount: previouslyConsolidatedCount,
                effectiveSystemPrompt: effectivePrompt
            )
        }

        let projectedMessages = clearingStaleToolOutputs(in: messages)
        let summaryReserveTokens = min(max(32, tokenBudget / 4), max(40, maxSummaryChars / charactersPerToken))
        let initialFit = fitting(projectedMessages, systemPrompt: systemPrompt, tokenBudget: tokenBudget)
        let droppedCountInitial = projectedMessages.count - initialFit.count

        if droppedCountInitial == 0, (existingSummary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
            return BudgetedConversation(
                keptMessages: initialFit,
                droppedMessages: [],
                updatedRollingSummary: nil,
                consolidatedMessageCount: 0,
                effectiveSystemPrompt: systemPrompt
            )
        }

        let adjustedBudget = max(64, tokenBudget - summaryReserveTokens)
        let kept = droppedCountInitial > 0
            ? fitting(projectedMessages, systemPrompt: systemPrompt, tokenBudget: adjustedBudget)
            : initialFit

        let keptIds = Set(kept.map(\.id))
        let firstKeptIndex = projectedMessages.firstIndex(where: { keptIds.contains($0.id) }) ?? projectedMessages.count
        let allDroppedPrefix = Array(projectedMessages.prefix(firstKeptIndex))
        let clampedPrevCount = min(max(0, previouslyConsolidatedCount), allDroppedPrefix.count)
        let newlyDropped = Array(allDroppedPrefix.dropFirst(clampedPrevCount))

        let summary = buildRollingSummary(
            existingSummary: existingSummary,
            newlyDroppedMessages: newlyDropped,
            maxSummaryChars: maxSummaryChars
        )
        let newConsolidatedCount = allDroppedPrefix.count
        let effectivePrompt = injectRollingSummary(summary, into: systemPrompt)

        return BudgetedConversation(
            keptMessages: kept,
            droppedMessages: allDroppedPrefix,
            updatedRollingSummary: summary,
            consolidatedMessageCount: newConsolidatedCount,
            effectiveSystemPrompt: effectivePrompt
        )
    }

    public static func buildRollingSummary(
        existingSummary: String?,
        newlyDroppedMessages: [AIChatMessage],
        maxSummaryChars: Int = 1_600
    ) -> String? {
        var lines: [String] = []
        if let existing = existingSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            lines.append(contentsOf: existing.components(separatedBy: .newlines).filter { !$0.isEmpty })
        }

        for message in newlyDroppedMessages {
            guard !message.isError, !message.isChapterBoundary, message.role != .system else { continue }
            let clean = message.content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !clean.isEmpty else { continue }
            let speaker: String
            switch message.role {
            case .user: speaker = "User"
            case .assistant: speaker = "Assistant"
            case .system: speaker = "System"
            }
            let snippet = clean.count > 180 ? String(clean.prefix(179)) + "…" : clean
            lines.append("- \(speaker): \(snippet)")
        }

        guard !lines.isEmpty else { return nil }

        while lines.count > 1 && lines.joined(separator: "\n").count > maxSummaryChars {
            lines.removeFirst()
        }
        let joined = lines.joined(separator: "\n")
        if joined.count > maxSummaryChars {
            return String(joined.suffix(maxSummaryChars))
        }
        return joined
    }

    public static func injectRollingSummary(_ summary: String?, into systemPrompt: String?) -> String? {
        guard let trimmed = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return systemPrompt
        }
        let block = """
        <session_rolling_summary>
        Earlier turns in this conversation (condensed for context continuity):
        \(trimmed)
        </session_rolling_summary>
        """
        if let base = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !base.isEmpty {
            if base.contains("<session_rolling_summary>") {
                return base
            }
            return base + "\n\n" + block
        }
        return block
    }

    static func messageText(_ message: AIChatMessage) -> String {
        let attachmentChars = message.attachments.reduce(0) { partial, attachment in
            partial + (attachment.textPreview?.count ?? 0)
        }
        let toolStepChars = message.toolSteps.reduce(0) { partial, step in
            partial + step.qualifiedName.count + step.argumentsSummary.count + step.resultPreview.count
        }
        return message.content + String(repeating: " ", count: min(attachmentChars + toolStepChars, 20_000))
    }
}
