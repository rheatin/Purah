// Tests/PurahCoreTests/AIAssistantAvailabilityTests.swift
import Testing
import Foundation
@testable import PurahCore
@testable import PurahUI

@Suite("AI Assistant Availability Tests", .serialized)
@MainActor
struct AIAssistantAvailabilityTests {

    /// Read-only settings double: the status only ever reads.
    private struct FakeStorage: PurahPluginStorage {
        var values: [String: String] = [:]
        var dataValues: [String: Data] = [:]
        func string(forKey key: String) -> String? { values[key] }
        func set(_ value: String?, forKey key: String) {}
        func double(forKey key: String) -> Double { 0 }
        func set(_ value: Double, forKey key: String) {}
        func bool(forKey key: String) -> Bool { false }
        func set(_ value: Bool, forKey key: String) {}
        func int(forKey key: String) -> Int { 0 }
        func set(_ value: Int, forKey key: String) {}
        func codable<T: Codable>(forKey key: String, as type: T.Type) -> T? {
            guard let data = dataValues[key] else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        func setCodable<T: Codable>(_ value: T?, forKey key: String) {}
        func removeObject(forKey key: String) {}
    }

    private struct FakeSecrets: SecretStore {
        var values: [String: String] = [:]
        func secret(forKey key: String) -> String? { values[key] }
        func setSecret(_ value: String?, forKey key: String) {}
    }

    @Test("A local CLI that exists is ready, and one that does not is not")
    func localCLI() throws {
        let executable = try makeExecutable()
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }

        let ready = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.localCLI.rawValue,
                "selectedCLI": AICLIExecutable.custom.rawValue,
                "customCLIPath": executable.path,
            ]),
            secretStore: FakeSecrets()
        )
        #expect(ready.state == .ready)
        #expect(ready.provider == .localCLI)

        let missing = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.localCLI.rawValue,
                "selectedCLI": AICLIExecutable.custom.rawValue,
                "customCLIPath": "/nonexistent/purah-agent",
            ]),
            secretStore: FakeSecrets()
        )
        #expect(missing.state == .unavailable, "a missing binary must never read as ready")
    }

    @Test("An HTTP provider with a key is configured but explicitly unverified")
    func httpConfigured() {
        let tracker = AIHTTPReachabilityTracker()
        let withKey = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
                "openAIBaseURL": "https://example.invalid/v1",
                "openAIModel": "gpt-test",
            ]),
            secretStore: FakeSecrets(values: ["ai.openAIAPIKey": "sk-test"]),
            reachability: tracker
        )
        #expect(withKey.state == .configuredUnverified, "no request is spent, so it cannot claim ready")
        #expect(withKey.detail == "gpt-test")
    }

    @Test("An HTTP provider missing either half is unavailable")
    func httpIncomplete() {
        let tracker = AIHTTPReachabilityTracker()
        let noKey = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
                "openAIBaseURL": "https://example.invalid/v1",
            ]),
            secretStore: FakeSecrets(),
            reachability: tracker
        )
        #expect(noKey.state == .unavailable)

        let noEndpoint = AIAssistantAvailability.current(
            storage: FakeStorage(values: ["selectedProvider": AIProviderKind.httpOpenAI.rawValue]),
            secretStore: FakeSecrets(values: ["ai.openAIAPIKey": "sk-test"]),
            reachability: tracker
        )
        #expect(noEndpoint.state == .unavailable)
    }

    @Test("Anthropic needs only its key; Ollama needs only its URL")
    func anthropicAndOllama() {
        let tracker = AIHTTPReachabilityTracker()
        let anthropic = AIAssistantAvailability.current(
            storage: FakeStorage(values: ["selectedProvider": AIProviderKind.httpAnthropic.rawValue]),
            secretStore: FakeSecrets(values: ["ai.anthropicAPIKey": "sk-ant"]),
            reachability: tracker
        )
        #expect(anthropic.state == .configuredUnverified)

        let ollama = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.httpOllama.rawValue,
                "ollamaBaseURL": "http://localhost:11434",
            ]),
            secretStore: FakeSecrets(),
            reachability: tracker
        )
        #expect(ollama.state == .configuredUnverified)

        let ollamaUnset = AIAssistantAvailability.current(
            storage: FakeStorage(values: ["selectedProvider": AIProviderKind.httpOllama.rawValue]),
            secretStore: FakeSecrets(),
            reachability: tracker
        )
        #expect(ollamaUnset.state == .unavailable)
    }

    @Test("Nothing saved means Apple Intelligence, never a crash")
    func defaultsToAppleIntelligence() {
        let availability = AIAssistantAvailability.current(
            storage: FakeStorage(),
            secretStore: FakeSecrets()
        )
        #expect(availability.provider == .appleIntelligence)
    }

    @Test("HTTP reachability tracker promotes configuredUnverified to ready on exact match and isolates keys/endpoints")
    func reachabilityTrackerPromotionAndIsolation() {
        let tracker = AIHTTPReachabilityTracker()
        let storage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIBaseURL": "https://api.example.invalid/v1/",
            "openAIModel": "gpt-4.1",
        ])
        let secrets = FakeSecrets(values: ["ai.openAIAPIKey": "sk-exact-1"])

        // 1. Unprobed -> .configuredUnverified
        let initial = AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker)
        #expect(initial.state == .configuredUnverified)
        #expect(tracker.revision == 0)

        // 2. recordSuccess with normalized endpoint/key -> .ready
        tracker.recordSuccess(
            provider: .httpOpenAI,
            endpoint: "  HTTPS://API.EXAMPLE.INVALID/v1  ",
            apiKey: " sk-exact-1 "
        )
        let afterSuccess = AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker)
        #expect(afterSuccess.state == .ready)
        #expect(afterSuccess.detail == "gpt-4.1")
        let revAfterFirstSuccess = tracker.revision
        #expect(revAfterFirstSuccess == 1)

        // Repeated success on same state does not spam revision
        tracker.recordSuccess(provider: .httpOpenAI, endpoint: "https://api.example.invalid/v1", apiKey: "sk-exact-1")
        #expect(tracker.revision == revAfterFirstSuccess)

        // 3. Changing API key or endpoint URL invalidates match -> back to .configuredUnverified
        let differentKey = AIAssistantAvailability.current(
            storage: storage,
            secretStore: FakeSecrets(values: ["ai.openAIAPIKey": "sk-exact-2"]),
            reachability: tracker
        )
        #expect(differentKey.state == .configuredUnverified)

        let differentEndpoint = AIAssistantAvailability.current(
            storage: FakeStorage(values: [
                "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
                "openAIBaseURL": "https://other.example.invalid/v1",
                "openAIModel": "gpt-4.1",
            ]),
            secretStore: secrets,
            reachability: tracker
        )
        #expect(differentEndpoint.state == .configuredUnverified)

        // Target key never stores raw secrets in plaintext
        let key = AIHTTPReachabilityTracker.targetKey(
            provider: .httpOpenAI,
            endpoint: "https://api.example.invalid/v1/",
            apiKey: "sk-exact-1"
        )
        #expect(!key.contains("sk-exact-1"))
    }

    @Test("HTTP reachability failure transitions to unreachable with detail and recovers on success across providers")
    func reachabilityFailureAndRecovery() {
        let tracker = AIHTTPReachabilityTracker()

        // OpenAI with model
        let openAIStorage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIBaseURL": "https://openrouter.ai/api/v1",
            "openAIModel": "qwen-plus",
        ])
        let openAISecrets = FakeSecrets(values: ["ai.openAIAPIKey": "sk-or"])

        tracker.recordFailure(
            provider: .httpOpenAI,
            endpoint: "https://openrouter.ai/api/v1",
            apiKey: "sk-or",
            reason: "HTTP 401 Unauthorized"
        )
        let failedOpenAI = AIAssistantAvailability.current(
            storage: openAIStorage,
            secretStore: openAISecrets,
            reachability: tracker
        )
        #expect(failedOpenAI.state == .unreachable)
        #expect(failedOpenAI.detail == "qwen-plus · HTTP 401 Unauthorized")

        tracker.recordSuccess(
            provider: .httpOpenAI,
            endpoint: "https://openrouter.ai/api/v1",
            apiKey: "sk-or"
        )
        let recoveredOpenAI = AIAssistantAvailability.current(
            storage: openAIStorage,
            secretStore: openAISecrets,
            reachability: tracker
        )
        #expect(recoveredOpenAI.state == .ready)
        #expect(recoveredOpenAI.detail == "qwen-plus")

        // Anthropic (default endpoint) & Ollama (empty model)
        let anthropicStorage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpAnthropic.rawValue,
        ])
        let anthropicSecrets = FakeSecrets(values: ["ai.anthropicAPIKey": "sk-ant"])
        tracker.recordSuccess(provider: .httpAnthropic, endpoint: nil, apiKey: "sk-ant")
        #expect(
            AIAssistantAvailability.current(
                storage: anthropicStorage,
                secretStore: anthropicSecrets,
                reachability: tracker
            ).state == .ready
        )

        let ollamaStorage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpOllama.rawValue,
            "ollamaBaseURL": "http://localhost:11434",
        ])
        tracker.recordFailure(
            provider: .httpOllama,
            endpoint: "http://localhost:11434",
            apiKey: nil,
            reason: "Connection refused"
        )
        let failedOllama = AIAssistantAvailability.current(
            storage: ollamaStorage,
            secretStore: FakeSecrets(),
            reachability: tracker
        )
        #expect(failedOllama.state == .unreachable)
        #expect(failedOllama.detail == "Connection refused")
    }

    @Test("AIAssistantService records reachability on HTTP 200, HTTP 401/500 failure, and ignores cancellation")
    func serviceStreamUpdatesReachabilityTracker() async throws {
        let tracker = AIHTTPReachabilityTracker()
        let storage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIBaseURL": "https://mock.example.invalid/v1",
            "openAIModel": "gpt-4o-mini",
        ])
        let secrets = FakeSecrets(values: ["ai.openAIAPIKey": "sk-mock"])

        enum TransportMode: Sendable {
            case success
            case httpError(Int)
            case urlCancelled
            case cancellationError
        }

        final class ModeBox: @unchecked Sendable {
            private let lock = NSLock()
            var mode: TransportMode = .success
            func get() -> TransportMode { lock.withLock { mode } }
            func set(_ newMode: TransportMode) { lock.withLock { mode = newMode } }
        }

        let box = ModeBox()
        let service = AIAssistantService(
            httpDataTransport: { request in
                switch box.get() {
                case .success:
                    let sse = """
                    data: {"choices":[{"delta":{"content":"Hello"}}]}

                    data: [DONE]
                    """
                    let ok = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/event-stream"]
                    )!
                    return (Data(sse.utf8), ok)
                case .httpError(let code):
                    let err = HTTPURLResponse(
                        url: request.url!,
                        statusCode: code,
                        httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!
                    return (Data(), err)
                case .urlCancelled:
                    throw URLError(.cancelled)
                case .cancellationError:
                    throw CancellationError()
                }
            },
            reachabilityTracker: tracker
        )

        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker).state
                == .configuredUnverified
        )

        // 1. Successful SSE response -> .ready
        let reply = try await service.streamChat(
            messages: [AIChatMessage(role: .user, content: "hi")],
            provider: .httpOpenAI,
            apiKey: "sk-mock",
            endpoint: "https://mock.example.invalid/v1",
            model: "gpt-4o-mini"
        )
        #expect(reply == "Hello")
        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker).state
                == .ready
        )

        // 2. Cancellation errors do NOT overwrite .ready
        box.set(.urlCancelled)
        await #expect(throws: URLError.self) {
            try await service.streamChat(
                messages: [AIChatMessage(role: .user, content: "cancel1")],
                provider: .httpOpenAI,
                apiKey: "sk-mock",
                endpoint: "https://mock.example.invalid/v1",
                model: "gpt-4o-mini"
            )
        }
        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker).state
                == .ready
        )

        box.set(.cancellationError)
        await #expect(throws: CancellationError.self) {
            try await service.streamChat(
                messages: [AIChatMessage(role: .user, content: "cancel2")],
                provider: .httpOpenAI,
                apiKey: "sk-mock",
                endpoint: "https://mock.example.invalid/v1",
                model: "gpt-4o-mini"
            )
        }
        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker).state
                == .ready
        )

        // 3. HTTP 401 failure -> .unreachable
        box.set(.httpError(401))
        await #expect(throws: AIAssistantError.self) {
            try await service.streamChat(
                messages: [AIChatMessage(role: .user, content: "fail")],
                provider: .httpOpenAI,
                apiKey: "sk-mock",
                endpoint: "https://mock.example.invalid/v1",
                model: "gpt-4o-mini"
            )
        }
        let failedAvail = AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker)
        #expect(failedAvail.state == .unreachable)
        #expect(failedAvail.detail?.contains("gpt-4o-mini") == true)

        // 4. Subsequent HTTP 200 recovers -> .ready
        box.set(.success)
        _ = try await service.streamChat(
            messages: [AIChatMessage(role: .user, content: "recover")],
            provider: .httpOpenAI,
            apiKey: "sk-mock",
            endpoint: "https://mock.example.invalid/v1",
            model: "gpt-4o-mini"
        )
        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets, reachability: tracker).state
                == .ready
        )
    }

    @Test("PurahAIService.ask still allows retries when availability state is unreachable")
    func purahAIServiceAllowsRetriesWhenUnreachable() async throws {
        let uniqueEndpoint = "https://unreachable-\(UUID().uuidString).invalid/v1"
        AIHTTPReachabilityTracker.shared.recordFailure(
            provider: .httpOpenAI,
            endpoint: uniqueEndpoint,
            apiKey: "sk-retry-test",
            reason: "Transient timeout"
        )
        defer { AIHTTPReachabilityTracker.shared.reset() }

        let storage = FakeStorage(values: [
            "selectedProvider": AIProviderKind.httpOpenAI.rawValue,
            "openAIBaseURL": uniqueEndpoint,
            "openAIModel": "gpt-4o-mini",
        ])
        let secrets = FakeSecrets(values: ["ai.openAIAPIKey": "sk-retry-test"])

        #expect(
            AIAssistantAvailability.current(storage: storage, secretStore: secrets).state == .unreachable
        )

        let stubAssistant = AIAssistantService(transport: { _, _, _, _ in
            "Recovered answer"
        })
        let answer = try await PurahAIService.ask(
            "Summarise this",
            storage: storage,
            secretStore: secrets,
            assistant: stubAssistant
        )
        #expect(answer == "Recovered answer")
    }

    @Test("fetchAvailableModels updates reachability tracker for OpenAI, Ollama, and Anthropic")
    func fetchAvailableModelsUpdatesReachability() async throws {
        final class FlagBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            func get() -> Bool { lock.withLock { value } }
            func set(_ newValue: Bool) { lock.withLock { value = newValue } }
        }

        // 1. OpenAI: HTTP 200 -> .reachable, HTTP 500 -> .failed
        let oaiTracker = AIHTTPReachabilityTracker()
        let oaiFailFlag = FlagBox()
        let oaiService = AIAssistantService(
            httpDataTransport: { request in
                if oaiFailFlag.get() {
                    let err = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(), err)
                }
                let ok = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"data":[{"id":"gpt-4o-mini"}]}"#.utf8), ok)
            },
            reachabilityTracker: oaiTracker
        )
        let oaiModels = try await oaiService.fetchAvailableModels(
            provider: .httpOpenAI,
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-oai"
        )
        #expect(oaiModels == ["gpt-4o-mini"])
        #expect(oaiTracker.status(provider: .httpOpenAI, endpoint: "https://api.openai.com/v1", apiKey: "sk-oai") == .reachable)

        oaiFailFlag.set(true)
        await #expect(throws: AIAssistantError.self) {
            try await oaiService.fetchAvailableModels(
                provider: .httpOpenAI,
                baseURL: "https://api.openai.com/v1",
                apiKey: "sk-oai"
            )
        }
        if case .failed = oaiTracker.status(provider: .httpOpenAI, endpoint: "https://api.openai.com/v1", apiKey: "sk-oai") {
            // expected
        } else {
            Issue.record("Expected .failed status after HTTP 500 on OpenAI /models")
        }

        // 2. Ollama: /api/tags HTTP 200 -> .reachable; both probes failing -> .failed
        let ollamaTracker = AIHTTPReachabilityTracker()
        let ollamaOkService = AIAssistantService(
            httpDataTransport: { request in
                let ok = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"models":[{"name":"qwen2.5:7b"}]}"#.utf8), ok)
            },
            reachabilityTracker: ollamaTracker
        )
        let ollamaModels = try await ollamaOkService.fetchAvailableModels(
            provider: .httpOllama,
            baseURL: "http://localhost:11434",
            apiKey: ""
        )
        #expect(ollamaModels == ["qwen2.5:7b"])
        #expect(ollamaTracker.status(provider: .httpOllama, endpoint: "http://localhost:11434", apiKey: nil) == .reachable)

        let ollamaDownService = AIAssistantService(
            httpDataTransport: { _ in
                throw URLError(.cannotConnectToHost)
            },
            reachabilityTracker: ollamaTracker
        )
        let fallbackOllama = try await ollamaDownService.fetchAvailableModels(
            provider: .httpOllama,
            baseURL: "http://localhost:11434",
            apiKey: ""
        )
        #expect(!fallbackOllama.isEmpty)
        if case .failed = ollamaTracker.status(provider: .httpOllama, endpoint: "http://localhost:11434", apiKey: nil) {
            // expected
        } else {
            Issue.record("Expected .failed status when both Ollama probes fail")
        }

        // 3. Anthropic: HTTP 200 -> .reachable; HTTP 401 -> .failed
        let antTracker = AIHTTPReachabilityTracker()
        let antOkService = AIAssistantService(
            httpDataTransport: { request in
                let ok = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(#"{"data":[{"id":"claude-sonnet-4-20250514"}]}"#.utf8), ok)
            },
            reachabilityTracker: antTracker
        )
        let antModels = try await antOkService.fetchAvailableModels(
            provider: .httpAnthropic,
            baseURL: "https://api.anthropic.com/v1",
            apiKey: "sk-ant"
        )
        #expect(antModels == ["claude-sonnet-4-20250514"])
        #expect(antTracker.status(provider: .httpAnthropic, endpoint: "https://api.anthropic.com/v1", apiKey: "sk-ant") == .reachable)

        let antFailService = AIAssistantService(
            httpDataTransport: { request in
                let err = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), err)
            },
            reachabilityTracker: antTracker
        )
        _ = try await antFailService.fetchAvailableModels(
            provider: .httpAnthropic,
            baseURL: "https://api.anthropic.com/v1",
            apiKey: "sk-ant"
        )
        if case .failed = antTracker.status(provider: .httpAnthropic, endpoint: "https://api.anthropic.com/v1", apiKey: "sk-ant") {
            // expected
        } else {
            Issue.record("Expected .failed status after HTTP 401 on Anthropic /models")
        }
    }

    @Test("Mutating AIAssistantPluginState settings invalidates cachedAvailability and increments reachability revision")
    func pluginStateSettingsInvalidatesAvailability() throws {
        let suiteName = TestDefaults.uniqueName("avail_state_invalidation")
        let defaults = TestDefaults.make(suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_avail_state_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = ScopedPluginStorage(pluginId: "ai", defaults: defaults)
        let secretStore = InMemorySecretStore()
        let repo = PurahDiskRepository<AIChatSession>(
            pluginId: "ai_avail_test",
            customStorage: PurahPluginFileStorage(pluginId: "ai_avail_test", customBaseDirectory: tempDir)
        )
        let state = AIAssistantPluginState(
            storage: storage,
            repository: repo,
            secretStore: secretStore,
            aiService: AIAssistantService(transport: { _, _, _, _ in "ok" })
        )

        let tracker = AIHTTPReachabilityTracker.shared
        tracker.reset()
        defer { tracker.reset() }

        // 1. Switching provider invalidates cache & bumps revision; redundant write is a no-op
        state.refreshAvailability()
        #expect(state.cachedAvailability != nil)
        var rev = tracker.revision

        state.selectedProvider = .httpOpenAI
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        #expect(state.cachedAvailability != nil)
        rev = tracker.revision
        state.selectedProvider = .httpOpenAI
        #expect(state.cachedAvailability != nil)
        #expect(tracker.revision == rev)

        // 2. Updating OpenAI base URL, API key, and model invalidates cache & bumps revision
        state.openAIBaseURL = "https://custom.example.invalid/v1"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.openAIAPIKey = "sk-live-1"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.openAIModel = "gpt-4.1-mini"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        // No-op write to openAIModel does not spam revision
        state.refreshAvailability()
        rev = tracker.revision
        state.openAIModel = "gpt-4.1-mini"
        #expect(state.cachedAvailability != nil)
        #expect(tracker.revision == rev)

        // 3. Updating Anthropic / Ollama fields invalidates cache & bumps revision
        state.refreshAvailability()
        rev = tracker.revision
        state.anthropicBaseURL = "https://anthropic.example.invalid"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.anthropicAPIKey = "sk-ant-1"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.anthropicModel = "claude-sonnet-4-20250514"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.ollamaBaseURL = "http://127.0.0.1:11435"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.ollamaModel = "qwen2.5:14b"
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        // 4. Switching CLI & updating custom CLI path invalidates cache & bumps revision
        state.refreshAvailability()
        rev = tracker.revision
        state.selectedCLI = .custom
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        let executable = try makeExecutable()
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        state.refreshAvailability()
        rev = tracker.revision
        state.customCLIPath = executable.path
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        // 5. HTTP profile switching, updating, setAPIKey, and deleting invalidate cleanly (single bump on switch)
        let secondaryProfile = AIHTTPProviderProfile(
            id: "secondary-openai",
            name: "Secondary OpenAI",
            protocolKind: .openAICompatible,
            baseURL: "https://secondary.example.invalid/v1",
            model: "gpt-4.1"
        )
        let added = state.addHTTPProfile(secondaryProfile, apiKey: "sk-sec-1")
        state.refreshAvailability()
        rev = tracker.revision

        let defaultOpenAIId = state.profiles(for: .openAICompatible).first(where: { $0.id != added.id })!.id
        state.selectHTTPProfile(defaultOpenAIId, for: .openAICompatible)
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1, "mirrorActiveProfileToLegacyFields must not emit duplicate invalidations")

        state.refreshAvailability()
        rev = tracker.revision
        var edited = added
        edited.baseURL = "https://edited.example.invalid/v1"
        state.updateHTTPProfile(edited)
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.setAPIKey("sk-sec-2", for: edited)
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)

        state.refreshAvailability()
        rev = tracker.revision
        state.deleteHTTPProfile(id: edited.id)
        #expect(state.cachedAvailability == nil)
        #expect(tracker.revision == rev + 1)
    }

    private func makeExecutable() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah_avail_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("agent")
        try "#!/bin/sh\nexit 0\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
}
