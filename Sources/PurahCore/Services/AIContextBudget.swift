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

        let summaryReserveTokens = min(max(32, tokenBudget / 4), max(40, maxSummaryChars / charactersPerToken))
        let initialFit = fitting(messages, systemPrompt: systemPrompt, tokenBudget: tokenBudget)
        let droppedCountInitial = messages.count - initialFit.count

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
            ? fitting(messages, systemPrompt: systemPrompt, tokenBudget: adjustedBudget)
            : initialFit

        let keptIds = Set(kept.map(\.id))
        let firstKeptIndex = messages.firstIndex(where: { keptIds.contains($0.id) }) ?? messages.count
        let allDroppedPrefix = Array(messages.prefix(firstKeptIndex))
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
            guard !message.isError else { continue }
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
        return message.content + String(repeating: " ", count: min(attachmentChars, 20_000))
    }
}
