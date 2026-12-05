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

    static func messageText(_ message: AIChatMessage) -> String {
        let attachmentChars = message.attachments.reduce(0) { partial, attachment in
            partial + (attachment.textPreview?.count ?? 0)
        }
        return message.content + String(repeating: " ", count: min(attachmentChars, 20_000))
    }
}
