import Foundation
import Testing
@testable import PurahCore

@Suite("AI Context Budget")
struct AIContextBudgetTests {

    @Test("A short conversation is left untouched")
    func testShortConversationUnchanged() {
        let messages = [
            AIChatMessage(role: .user, content: "hello"),
            AIChatMessage(role: .assistant, content: "hi"),
            AIChatMessage(role: .user, content: "how are you")
        ]
        let fitted = AIContextBudget.fitting(messages, systemPrompt: "be brief", tokenBudget: 10_000)
        #expect(fitted.count == messages.count)
    }

    @Test("The newest user turn survives even when the budget is tiny")
    func testNewestTurnSurvives() {
        let messages = [
            AIChatMessage(role: .user, content: String(repeating: "old", count: 5_000)),
            AIChatMessage(role: .assistant, content: String(repeating: "reply", count: 5_000)),
            AIChatMessage(role: .user, content: "what did I ask")
        ]
        let fitted = AIContextBudget.fitting(messages, systemPrompt: nil, tokenBudget: 100)
        #expect(fitted.last?.content == "what did I ask")
    }

    @Test("Over-budget history drops the oldest turns, never the system prompt")
    func testDropsOldest() {
        let messages = (0..<40).map { index in
            AIChatMessage(role: index.isMultiple(of: 2) ? .user : .assistant, content: String(repeating: "x", count: 600))
        }
        let fitted = AIContextBudget.fitting(messages, systemPrompt: "system", tokenBudget: 500)
        #expect(!fitted.isEmpty)
        #expect(fitted.last?.content == messages.last?.content)
        #expect(fitted.count < messages.count)
    }

    @Test("A huge system prompt is not counted as free")
    func testSystemPromptCostsBudget() {
        let messages = [
            AIChatMessage(role: .user, content: String(repeating: "a", count: 900)),
            AIChatMessage(role: .assistant, content: String(repeating: "b", count: 900)),
            AIChatMessage(role: .user, content: "last")
        ]
        let withoutSystem = AIContextBudget.fitting(messages, systemPrompt: nil, tokenBudget: 700)
        let withSystem = AIContextBudget.fitting(messages, systemPrompt: String(repeating: "s", count: 2_000), tokenBudget: 700)
        #expect(withSystem.count <= withoutSystem.count)
    }

    @Test("Each provider gets a budget sized to its usual window")
    func testProviderBudgets() {
        #expect(AIContextBudget.tokenBudget(for: .appleIntelligence) < AIContextBudget.tokenBudget(for: .httpOpenAI))
        #expect(AIContextBudget.tokenBudget(for: .httpOllama) < AIContextBudget.tokenBudget(for: .httpAnthropic))
        #expect(AIContextBudget.tokenBudget(for: .localCLI) == AIContextBudget.defaultTokenBudget)
    }

    @Test("The provider overload applies the provider's budget")
    func testProviderOverloadTrims() {
        let messages = (0..<80).map { index in
            AIChatMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: String(repeating: "x", count: 900)
            )
        }
        let onDevice = AIContextBudget.fitting(messages, systemPrompt: nil, provider: .appleIntelligence)
        let cloud = AIContextBudget.fitting(messages, systemPrompt: nil, provider: .httpAnthropic)
        #expect(onDevice.count < cloud.count)
        #expect(onDevice.last?.content == messages.last?.content)
    }
}
