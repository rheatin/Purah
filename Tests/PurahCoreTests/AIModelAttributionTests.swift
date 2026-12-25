// Tests/PurahCoreTests/AIModelAttributionTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

/// The AI drawer used to say only which *provider* was configured, never which
/// model answered. A provider string is not the answer to "who wrote this":
/// OpenAI-compatible endpoints are routinely proxies, and a session outlives
/// any single choice.
@Suite("AI Model Attribution")
@MainActor
struct AIModelAttributionTests {

    // MARK: - Reading what the server reports

    @Test("An OpenAI-compatible chunk names its model at the top level")
    func testTopLevelModel() {
        let event: [String: Any] = [
            "model": "workbuddy/hy3",
            "choices": [["delta": ["content": "hi"]]]
        ]
        #expect(AIAssistantService.servedModelName(in: event) == "workbuddy/hy3")
    }

    @Test("An Anthropic message_start nests the model inside `message`")
    func testNestedAnthropicModel() {
        // The shape Anthropic actually sends; a top-level-only reader would
        // report nothing and fall back to the requested string forever.
        let event: [String: Any] = [
            "type": "message_start",
            "message": [
                "id": "msg_1",
                "model": "claude-sonnet-5-5",
                "role": "assistant"
            ]
        ]
        #expect(AIAssistantService.servedModelName(in: event) == "claude-sonnet-5-5")
    }

    @Test("An event with no model reports nothing rather than an empty string")
    func testNoModel() {
        #expect(AIAssistantService.servedModelName(in: ["choices": []]) == nil)
        #expect(AIAssistantService.servedModelName(in: ["model": ""]) == nil)
        #expect(AIAssistantService.servedModelName(in: ["model": "   "]) == nil)
        // A nested message without a model must not shadow a top-level one.
        let mixed: [String: Any] = ["message": ["id": "x"], "model": "outer-model"]
        #expect(AIAssistantService.servedModelName(in: mixed) == "outer-model")
    }

    // MARK: - Persistence

    @Test("A message round-trips its model attribution through JSON")
    func testAttributionSurvivesCoding() throws {
        let original = AIChatMessage(
            role: .assistant,
            content: "answer",
            resolvedModel: "workbuddy/hy3",
            providerKind: .httpOpenAI
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AIChatMessage.self, from: data)
        #expect(decoded.resolvedModel == "workbuddy/hy3")
        #expect(decoded.providerKind == .httpOpenAI)
    }

    @Test("A message written before attribution existed still decodes")
    func testLegacyMessageDecodes() throws {
        // Exactly the shape on disk in the user's own index.json today: no
        // `resolvedModel`, no `providerKind`. A required field would make every
        // historical transcript unreadable.
        let legacy = """
        {
          "id": "3F2504E0-4F89-11D3-9A0C-0305E82C3301",
          "role": "assistant",
          "content": "older answer",
          "choices": [],
          "attachments": [],
          "timestamp": 814717645.834858,
          "roleTitle": "AI Assistant"
        }
        """
        let decoded = try JSONDecoder().decode(AIChatMessage.self, from: Data(legacy.utf8))
        #expect(decoded.content == "older answer")
        #expect(decoded.resolvedModel == nil)
        #expect(decoded.providerKind == nil)
    }

    // MARK: - Which models answered

    @Test("A session reports every model that answered, newest first, without repeats")
    func testAnsweredModelsDistinctAndOrdered() {
        let session = AIChatSession(
            messages: [
                AIChatMessage(role: .user, content: "q1"),
                AIChatMessage(role: .assistant, content: "a1",
                              resolvedModel: "old-model"),
                AIChatMessage(role: .user, content: "q2"),
                AIChatMessage(role: .assistant, content: "a2",
                              resolvedModel: "new-model"),
                AIChatMessage(role: .user, content: "q3"),
                AIChatMessage(role: .assistant, content: "a3",
                              resolvedModel: "new-model")
            ]
        )
        #expect(session.answeredModels == ["new-model", "old-model"])
    }

    @Test("A session whose answers predate attribution reports no models")
    func testAnsweredModelsEmptyForLegacy() {
        let session = AIChatSession(
            messages: [
                AIChatMessage(role: .user, content: "q"),
                AIChatMessage(role: .assistant, content: "a", resolvedModel: "  ")
            ]
        )
        // Whitespace is absence, not a model named " ".
        #expect(session.answeredModels.isEmpty)
    }

    @Test("User messages never contribute a model")
    func testOnlyAssistantMessagesCount() {
        let session = AIChatSession(
            messages: [
                AIChatMessage(role: .user, content: "q", resolvedModel: "not-a-model")
            ]
        )
        #expect(session.answeredModels.isEmpty)
    }

    // MARK: - Export

    @Test("Exported Markdown attributes each answer to its model")
    func testExportCarriesAttribution() {
        let storage = ScopedPluginStorage(
            pluginId: "ai_test_attribution",
            defaults: TestDefaults.make("test_ai_attribution")
        )
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_test_attribution")
        let state = AIAssistantPluginState(storage: storage, repository: repo)

        let session = AIChatSession(
            title: "Two models",
            messages: [
                AIChatMessage(role: .user, content: "first"),
                AIChatMessage(role: .assistant, content: "one",
                              resolvedModel: "model-a", providerKind: .httpOpenAI),
                AIChatMessage(role: .user, content: "second"),
                AIChatMessage(role: .assistant, content: "two",
                              resolvedModel: "model-b", providerKind: .httpAnthropic)
            ],
            providerKind: .httpAnthropic
        )

        let md = state.exportSessionMarkdown(session: session)
        // The session line lists both, so the archive does not claim the whole
        // conversation was one model.
        #expect(md.contains("**Models**: model-b, model-a"))
        // And each answer is attributed where it appears.
        #expect(md.contains("### AI Assistant") && md.contains("model-a · OpenAI Compatible"))
        #expect(md.contains("model-b · Anthropic Claude"))
    }

    @Test("Export omits the Models line when nothing recorded a model")
    func testExportWithoutAttribution() {
        let storage = ScopedPluginStorage(
            pluginId: "ai_test_attr_legacy",
            defaults: TestDefaults.make("test_ai_attr_legacy")
        )
        let repo = PurahDiskRepository<AIChatSession>(pluginId: "ai_test_attr_legacy")
        let state = AIAssistantPluginState(storage: storage, repository: repo)

        let session = AIChatSession(
            title: "Legacy",
            messages: [AIChatMessage(role: .assistant, content: "answer")],
            providerKind: .httpOpenAI
        )
        let md = state.exportSessionMarkdown(session: session)
        #expect(!md.contains("**Models**"))
        // An empty attribution must not leave a dangling separator.
        #expect(!md.contains(" · )"))
    }

    // MARK: - Model-routing honesty (Zero silent model substitution)

    @Test("isModelNotFoundResponse distinguishes removed models from bad URLs and tools/vision errors")
    func testIsModelNotFoundResponseClassification() {
        let catalog = ["amd-cloud/DeepSeek-V4.1-Flash", "auto/hy4.1-flash"]

        // 404 + removed model with non-empty catalog -> true
        #expect(AIAssistantService.isModelNotFoundResponse(
            statusCode: 404,
            responseBody: "",
            requestedModel: "auto/hy4flash-free",
            discoveredModels: catalog
        ))

        // 404 + model in catalog + generic URL error -> false
        #expect(!AIAssistantService.isModelNotFoundResponse(
            statusCode: 404,
            responseBody: "404 page not found",
            requestedModel: "auto/hy4.1-flash",
            discoveredModels: catalog
        ))

        // 404 + empty catalog + body mentioning model_not_found -> true
        #expect(AIAssistantService.isModelNotFoundResponse(
            statusCode: 404,
            responseBody: #"{"error":{"code":"model_not_found","message":"The requested model does not exist"}}"#,
            requestedModel: "auto/hy4flash-free",
            discoveredModels: []
        ))

        // 404 + empty catalog + generic 404 page -> false
        #expect(!AIAssistantService.isModelNotFoundResponse(
            statusCode: 404,
            responseBody: "404 page not found",
            requestedModel: "auto/hy4flash-free",
            discoveredModels: []
        ))

        // 400 + model_not_found -> true
        #expect(AIAssistantService.isModelNotFoundResponse(
            statusCode: 400,
            responseBody: #"{"error":{"code":"model_not_found","message":"Model does not exist"}}"#,
            requestedModel: "auto/hy4flash-free",
            discoveredModels: []
        ))

        // 400 + tools not supported -> false (must not interfere with tools fallback)
        #expect(!AIAssistantService.isModelNotFoundResponse(
            statusCode: 400,
            responseBody: #"{"error":{"message":"tools not supported by this model"}}"#,
            requestedModel: "auto/hy4.1-flash",
            discoveredModels: []
        ))

        // 400 + vision/image unsupported -> false (must not interfere with OCR fallback)
        #expect(!AIAssistantService.isModelNotFoundResponse(
            statusCode: 400,
            responseBody: #"{"error":{"message":"This model does not support image inputs"}}"#,
            requestedModel: "auto/hy4.1-flash",
            discoveredModels: []
        ))
    }

    @Test("HTTP 404 on a removed model throws modelNotFound without silent substitution")
    func testHTTP404NeverSilentlySubstitutesAnotherModel() async {
        final class Counter: @unchecked Sendable {
            var chatPostCount = 0
        }
        let counter = Counter()
        let service = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            if url.path.hasSuffix("/chat/completions") {
                counter.chatPostCount += 1
                let body = Data(#"{"error":{"code":"model_not_found","message":"Model auto/hy4flash-free does not exist"}}"#.utf8)
                let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
                return (body, response)
            }
            if url.path.hasSuffix("/models") {
                let body = Data(#"{"data":[{"id":"auto/hy4.1-flash"},{"id":"amd-cloud/DeepSeek-V4.1-Flash"}]}"#.utf8)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (body, response)
            }
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        })

        let settings = AISettingsSnapshot.resolve(
            provider: .httpOpenAI,
            cli: .claude,
            openAIAPIKey: "test-key",
            openAIBaseURL: "https://mock.gateway.local/v1",
            openAIModel: "auto/hy4flash-free"
        )
        let request = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: "hi")],
            settings: settings
        )

        do {
            _ = try await service.streamChat(request)
            Issue.record("Expected AIAssistantError.modelNotFound, but streamChat succeeded")
        } catch let error as AIAssistantError {
            guard case .modelNotFound(let model, let availableModels) = error else {
                Issue.record("Expected .modelNotFound, got \(error)")
                return
            }
            #expect(model == "auto/hy4flash-free")
            #expect(availableModels == ["amd-cloud/DeepSeek-V4.1-Flash", "auto/hy4.1-flash"])
            #expect(counter.chatPostCount == 1, "Must never silently retry chat completions with a different model")
        } catch {
            Issue.record("Expected AIAssistantError, got \(error)")
        }
    }

    @Test("HTTP 404 on a bad endpoint URL preserves invalidResponse(statusCode: 404)")
    func testHTTP404BadEndpointPreservesInvalidResponse() async {
        let service = AIAssistantService(httpDataTransport: { request in
            let url = request.url!
            let body = Data("404 page not found".utf8)
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (body, response)
        })

        let settings = AISettingsSnapshot.resolve(
            provider: .httpOpenAI,
            cli: .claude,
            openAIAPIKey: "test-key",
            openAIBaseURL: "https://mock.gateway.local/wrong-prefix",
            openAIModel: "gpt-4o"
        )
        let request = AIExecutionRequest(
            messages: [AIChatMessage(role: .user, content: "hi")],
            settings: settings
        )

        do {
            _ = try await service.streamChat(request)
            Issue.record("Expected AIAssistantError.invalidResponse(statusCode: 404)")
        } catch let error as AIAssistantError {
            guard case .invalidResponse(let statusCode) = error else {
                Issue.record("Expected .invalidResponse(404), got \(error)")
                return
            }
            #expect(statusCode == 404)
        } catch {
            Issue.record("Expected AIAssistantError, got \(error)")
        }
    }

    @Test("AIAssistantService source contains no silent 404 model auto-heal substitution")
    func testNoSilent404AutoHealInServiceSource() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let servicePath = repoRoot
            .appendingPathComponent("Sources/PurahCore/Services/AIAssistantService.swift")
        let source = try String(contentsOf: servicePath, encoding: .utf8)
        #expect(!source.contains("discoveredModels?.first"))
        #expect(!source.contains("Auto-healing model error 404"))
    }

    @Test("AIAssistantError.modelNotFound formats a clear localized description with the missing model")
    func testModelNotFoundErrorDescriptionAndLocalization() {
        let error = AIAssistantError.modelNotFound(
            model: "auto/hy4flash-free",
            availableModels: ["auto/hy4.1-flash"]
        )
        let description = error.errorDescription ?? ""
        #expect(description.contains("auto/hy4flash-free"))
        #expect(!description.contains("ai.error.modelNotFound"))

        let loc = TestDefaults.makeLocalizationManager("test_ai_model_not_found_loc")
        for language in [AppLanguage.english, .chinese, .traditionalChinese] {
            loc.currentLanguage = language
            let formattedError = loc.formatted("ai.error.modelNotFound", string: "auto/hy4flash-free")
            #expect(formattedError.contains("auto/hy4flash-free"))
            #expect(formattedError != "ai.error.modelNotFound")

            let hint = loc.localized("ai.model.unavailableHint")
            #expect(hint != "ai.model.unavailableHint")

            let tooltip = loc.formatted("ai.model.unavailableTooltip", string: "auto/hy4flash-free")
            #expect(tooltip.contains("auto/hy4flash-free"))
            #expect(tooltip != "ai.model.unavailableTooltip")
        }
    }
}
